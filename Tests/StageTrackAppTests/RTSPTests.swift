import CoreVideo
import Foundation
import Network
import XCTest
@testable import StageTrackCore

/// A loopback-only RTSP server. It challenges the client, sends interleaved
/// RTP, and drops the first session. No service, webcam or external asset.
@MainActor
final class LocalRTSP {
    // SPS/PPS/IDR for a 160×90 solid-red frame generated with FFmpeg's
    // color=red:s=160x90:r=20 and a single-threaded baseline H.264 encoder.
    private let sps = "Z0LACtwo35MBEAAAAwAQAAADAojxIng="
    private let pps = "aM4PyA=="
    private let idr = "ZYiEOhGKAAIY8cAAQPY4AAh5ScnJycnJycnJ111111111111111111111111111111111111111111111111114="
    private let listener: NWListener
    private var connection: NWConnection?
    private var streamTask: Task<Void, Never>?
    private var buffer = Data()
    var login = StreamLogin(username: "operator", password: "local")
    var dropFirstAutomatically = true
    var stall = false
    /// Method whose request closes the session instead of getting a reply.
    var dropOn: String?
    private(set) var plays = 0
    private(set) var authOK = false
    private(set) var connected = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] client in
            MainActor.assumeIsolated {
                guard let self else { client.cancel(); return }
                self.streamTask?.cancel()
                self.connection?.cancel()
                self.buffer = Data()
                self.connection = client
                self.connected = true
                client.start(queue: .main)
                self.read(client)
            }
        }
        listener.start(queue: .main)
        let deadline = ContinuousClock.now + .seconds(3)
        while (listener.port?.rawValue ?? 0) == 0 {
            if .now > deadline { throw CameraError.notReady }
            try await Task.sleep(for: .milliseconds(10))
        }
        var camera = CameraConfiguration()
        camera.host = "127.0.0.1"
        camera.rtspPort = Int(try XCTUnwrap(listener.port).rawValue)
        return try camera.streamURL(login: login)
    }

    func drop() {
        streamTask?.cancel()
        connection?.cancel()
    }

    func close() {
        drop()
        listener.cancel()
    }

    private func read(_ client: NWConnection) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, done, error in
            MainActor.assumeIsolated {
                guard let self, self.connection === client else { return }
                if let bytes { self.buffer.append(bytes) }
                while let separator = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let header = String(decoding: self.buffer[..<separator.lowerBound], as: UTF8.self)
                    self.buffer.removeSubrange(..<separator.upperBound)
                    self.respond(header, to: client)
                }
                if done || error != nil { self.connected = false }
                else { self.read(client) }
            }
        }
    }

    private func respond(_ header: String, to client: NWConnection) {
        if let dropOn, header.hasPrefix(dropOn + " ") { client.cancel(); return }
        let lines = header.components(separatedBy: "\r\n")
        guard let seq = lines.first(where: { $0.hasPrefix("CSeq:") }) else { return }
        var status = "200 OK"
        var extra = ""
        var body = ""
        let authorization = Data("\(login.username):\(login.password)".utf8).base64EncodedString()
        if header.contains("Authorization: Basic \(authorization)") { authOK = true }
        if header.hasPrefix("OPTIONS ") {
            extra = "Public: OPTIONS, DESCRIBE, SETUP, PLAY, TEARDOWN\r\n"
        } else if header.hasPrefix("DESCRIBE ") && !header.contains("Authorization: Basic \(authorization)") {
            status = "401 Unauthorized"
            extra = "WWW-Authenticate: Basic realm=\"stage\"\r\n"
        } else if header.hasPrefix("DESCRIBE ") {
            body = [
                "v=0", "o=- 0 0 IN IP4 127.0.0.1", "s=StageTrack", "c=IN IP4 127.0.0.1", "t=0 0",
                "a=control:*", "m=video 0 RTP/AVP 96", "a=rtpmap:96 H264/90000",
                "a=fmtp:96 packetization-mode=1;sprop-parameter-sets=\(sps),\(pps)",
                "a=framerate:20", "a=control:trackID=0", "",
            ].joined(separator: "\r\n")
            extra = "Content-Type: application/sdp\r\n"
        } else if header.hasPrefix("SETUP ") {
            extra = "Session: ABCD\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n"
        } else {
            extra = "Session: ABCD\r\n"
        }
        let reply = "RTSP/1.0 \(status)\r\n\(seq)\r\n\(extra)Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
        client.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
        if header.hasPrefix("PLAY ") {
            plays += 1
            if stall { return }
            let nals = [sps, pps, idr].compactMap { Data(base64Encoded: $0) }
            streamTask = Task { [weak self] in
                var serial: UInt16 = 0
                for frame in 0..<120 {
                    guard let self, !Task.isCancelled, self.connection === client else { return }
                    if self.dropFirstAutomatically && self.plays == 1 && frame == 35 { client.cancel(); return }
                    // Deliberately jump the RTP timestamp by four seconds.
                    // Constant-frame-rate conversion would invent 80 copies.
                    let t = UInt32(frame * 4_500 + (frame < 16 ? 0 : 360_000))
                    var packets = Data()
                    for (index, nal) in nals.enumerated() {
                        serial &+= 1
                        let marker: UInt8 = index == 2 ? 0xE0 : 0x60
                        packets.append(contentsOf: [
                            0x24, 0, 0, UInt8(12 + nal.count), 0x80, marker,
                            UInt8(serial >> 8), UInt8(truncatingIfNeeded: serial),
                            UInt8(t >> 24), UInt8(truncatingIfNeeded: t >> 16),
                            UInt8(truncatingIfNeeded: t >> 8), UInt8(truncatingIfNeeded: t), 0, 0, 0, 1,
                        ])
                        packets.append(nal)
                    }
                    client.send(content: packets, completion: .contentProcessed { _ in })
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
        }
    }
}

final class RTSPTests: XCTestCase {
    @MainActor
    func testCancelWhileWaitingForFirstFrameAndRejectDuplicateSubscriber() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg for the local RTSP integration test.") }
        let server = try LocalRTSP()
        defer { server.close() }
        server.stall = true
        let source = try FFmpegVideoSource(url: await server.start())
        let active = source.events()
        for await _ in source.events() { XCTFail("This decoder supports one subscriber") }
        let deadline = ContinuousClock.now + .seconds(4)
        while server.plays == 0, .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.plays, 1)
        let start = ContinuousClock.now
        await source.stop()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        for await event in active {
            if case .frame = event { XCTFail("Stalled server supplied no frames") }
        }
        let drain = ContinuousClock.now + .seconds(1)
        while server.connected, .now < drain { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(server.connected)
        await source.stop()
    }

    @MainActor
    func testEscapedLoginAndImmediateStopDuringBackoff() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg for the local RTSP integration test.") }
        let server = try LocalRTSP()
        defer { server.close() }
        server.login = StreamLogin(username: "operator@stage", password: "local:/@ #50%'")
        let source = try FFmpegVideoSource(url: await server.start())
        let safety = Task {
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { source.cancel() }
        }
        defer { safety.cancel() }
        var received = false
        var retry: Int?
        for await event in source.events() {
            if case .frame = event { received = true }
            if case .reconnecting(let seconds, _) = event { retry = seconds; break }
        }
        let start = ContinuousClock.now
        await source.stop()
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        XCTAssertTrue(server.authOK)
        XCTAssertTrue(received)
        XCTAssertEqual(retry, 1)
        XCTAssertEqual(server.plays, 1)
    }

    @MainActor
    func testRealFFmpegRetriesWhenCameraDropsTheHandshake() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg for the local RTSP integration test.") }
        let server = try LocalRTSP()
        defer { server.close() }
        server.dropOn = "DESCRIBE"
        let source = try FFmpegVideoSource(url: await server.start())
        let safety = Task {
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { source.cancel() }
        }
        defer { safety.cancel() }
        var retry: Int?
        loop: for await event in source.events() {
            switch event {
            case .reconnecting(let seconds, _): retry = seconds; break loop
            case .failed(let reason): XCTFail(reason); break loop
            case .connecting, .frame: break
            }
        }
        await source.stop()
        XCTAssertEqual(retry, 1)
    }

    @MainActor
    func testRealFFmpegAuthenticatedStreamDropReconnectAndStop() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg for the local RTSP integration test.") }
        let server = try LocalRTSP()
        defer { server.close() }
        let source = try FFmpegVideoSource(url: await server.start())
        var counts = [0, 0]
        var backoffs: [Int] = []
        var last: VideoFrame?
        let safety = Task {
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { source.cancel() }
        }
        defer { safety.cancel() }
        loop: for await event in source.events() {
            switch event {
            case .frame(let frame):
                last = frame
                counts[backoffs.isEmpty ? 0 : 1] += 1
                if counts[1] >= 2 { break loop }
            case .reconnecting(let delay, _):
                backoffs.append(delay)
                if backoffs.count > 1 { break loop }
            case .failed(let reason):
                XCTFail(reason)
                break loop
            case .connecting: break
            }
        }
        let start = ContinuousClock.now
        await source.stop()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        XCTAssertTrue(server.authOK)
        XCTAssertEqual(server.plays, 2)
        XCTAssertEqual(backoffs, [1])
        XCTAssertGreaterThan(counts[0], 0)
        XCTAssertLessThanOrEqual(counts[0], 35, "A timestamp gap must not become a burst of old frames")
        XCTAssertGreaterThanOrEqual(counts[1], 2)
        let frame = try XCTUnwrap(last)
        let buffer = frame.pixelBuffer
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw VideoError.pixelBuffer }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let offset = 270 * CVPixelBufferGetBytesPerRow(buffer) + 480 * 4
        let center = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).advanced(by: offset)
            .assumingMemoryBound(to: UInt8.self)
        XCTAssertLessThan(center[0], 10)
        XCTAssertLessThan(center[1], 10)
        XCTAssertGreaterThan(center[2], 240)
        XCTAssertEqual(center[3], 255)
        let deadline = ContinuousClock.now + .seconds(1)
        while server.connected, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(server.connected, "FFmpeg should close its RTSP socket on quit")
        print("Local RTSP: \(counts) red BGRA frames over two sessions; reconnect \(backoffs)s")
    }
}
