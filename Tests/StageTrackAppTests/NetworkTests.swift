import Foundation
import Network
import XCTest
@testable import StageTrackCore

/// Real NWConnection traffic, confined to an ephemeral IPv4 loopback port.
/// The peer is deliberately dumb: packet expectations are not re-encoded by it.
@MainActor
final class LoopbackPeer {
    let listener: NWListener
    private let transport: VISCATransport
    private var peer: NWConnection?
    private(set) var packets: [Data] = []
    private(set) var events: [ControlEvent] = []
    private(set) var ready = false

    init(_ mode: VISCATransport) throws {
        transport = mode
        let params: NWParameters = mode == .udp ? .udp : .tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start(header: Bool = true) async throws -> CameraConfiguration {
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .ready = state { self?.ready = true }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { connection.cancel(); return }
                self.peer = connection
                connection.start(queue: .main)
                self.read()
            }
        }
        listener.start(queue: .main)
        try await wait { self.ready }
        var config = CameraConfiguration()
        config.host = "127.0.0.1"
        config.transport = transport
        config.udpHeader = header
        config.port = Int(try XCTUnwrap(listener.port).rawValue)
        return config
    }

    func connect(header: Bool = true) async throws -> VISCAClient {
        let client = try VISCAClient(configuration: await start(header: header))
        client.onEvent = { [weak self] event in self?.events.append(event) }
        XCTAssertThrowsError(try client.send(.home))
        client.start()
        try await wait { client.isReady }
        return client
    }

    func read() {
        let handler: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = {
            [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, error == nil else { return }
                if let data { self.packets.append(data) }
                if self.transport == .udp || !done { self.read() }
            }
        }
        if transport == .tcp { peer?.receive(minimumIncompleteLength: 1, maximumLength: 1024, completion: handler) }
        else { peer?.receiveMessage(completion: handler) }
    }

    func reply(_ bytes: [UInt8]) {
        peer?.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    func wait(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            if .now > deadline {
                XCTFail("Timed out waiting for loopback peer", file: file, line: line)
                throw CameraError.notReady
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func dropPeer() {
        peer?.cancel()
        peer = nil
    }

    func close() {
        peer?.cancel()
        listener.cancel()
    }
}

final class NetworkTests: XCTestCase {
    @MainActor
    func testPT12XProbeUsesARawPositionInquiry() async throws {
        let server = try LoopbackPeer(.tcp)
        defer { server.close() }
        let config = try await server.start(header: false)
        XCTAssertEqual(config.generation, .pt12xSdiWhG2)
        XCTAssertEqual(config.transport, .tcp)
        XCTAssertFalse(config.udpHeader)
        let task = Task { @MainActor in
            await CameraProbe.inquire(config, timeout: .seconds(2))
        }
        try await server.wait { server.packets.joined().count >= 5 }
        XCTAssertEqual(Array(server.packets.joined()), [0x81, 0x09, 0x06, 0x12, 0xFF])
        // Ignore unrelated replies sharing the same TCP read as the result.
        server.reply([0x90, 0x41, 0xFF, 0x90, 0x51, 0xFF,
                      0x90, 0x50, 0, 0, 0, 3, 0xFF,
                      0x90, 0x50, 0, 0, 0, 1, 0, 0, 0, 2, 0xFF])
        let result = await task.value
        XCTAssertEqual(result, .reply(.panTilt(pan: 1, tilt: 2)))
        let text = CameraProbe.describe(result, configuration: config)
        XCTAssertTrue(text.contains("PT12X-SDI-WH-G2"))
        XCTAssertTrue(text.contains("did not move"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("password"))
    }

    @MainActor
    func testFramedDatagramOrderAndRealReply() async throws {
        let server = try LoopbackPeer(.udp)
        defer { server.close() }
        let client = try await server.connect()
        try client.send(.inquiry(.zoom))
        try client.send(.home)
        try await server.wait { server.packets.count == 2 }
        XCTAssertEqual(server.packets[0], Data([1, 16, 0, 5, 0, 0, 0, 0, 129, 9, 4, 71, 255]))
        XCTAssertEqual(server.packets[1], Data([1, 0, 0, 5, 0, 0, 0, 1, 129, 1, 6, 4, 255]))
        server.reply([1, 17, 0, 7, 0, 0, 0, 0, 144, 80, 1, 2, 3, 4, 255])
        try await server.wait { server.events.contains(.reply(.zoom(0x1234))) }
        await client.shutdown()
        XCTAssertThrowsError(try client.send(.home))
    }

    @MainActor
    func testRawDatagramsAndTCPReplyFragments() async throws {
        for transport in [VISCATransport.tcp, .udp] {
            let server = try LoopbackPeer(transport)
            defer { server.close() }
            let client = try await server.connect(header: false)
            try client.send(.inquiry(.panTilt))
            try await server.wait { server.packets.joined().count >= 5 }
            XCTAssertEqual(Array(server.packets.joined()), [129, 9, 6, 18, 255])
            if transport == .tcp {
                server.reply([144, 65, 255, 144, 80, 15])
                try await server.wait { server.events.contains(.reply(.acknowledgement(socket: 1))) }
                server.reply([15, 15, 15, 0, 1, 0, 0, 255])
            } else {
                server.reply([144, 80, 15, 15, 15, 15, 0, 1, 0, 0, 255])
            }
            try await server.wait { server.events.contains(.reply(.panTilt(pan: -1, tilt: 256))) }
            await client.shutdown()
        }
    }

    @MainActor
    func testDroppedStopRetriesOnceAndReportsUnconfirmed() async throws {
        let server = try LoopbackPeer(.udp)
        defer { server.close() }
        let client = try await server.connect()
        try client.send(.drive(.init(pan: 3, tilt: 0)))
        try client.send(.stop)
        try await server.wait { server.packets.count >= 2 }
        // A delayed completion for the drive must not confirm the stop.
        server.reply([1, 17, 0, 3, 0, 0, 0, 0, 144, 81, 255])
        try await server.wait { server.events.contains(.stopUnconfirmed) }
        XCTAssertEqual(server.packets.count, 3)
        XCTAssertEqual(server.packets[2], try VISCA.packet(.stop, transport: .udp, sequence: 2))
        await client.shutdown()
    }

    @MainActor
    func testRawCompletionFromDriveCannotSuppressRetryOfRejectedStop() async throws {
        let server = try LoopbackPeer(.tcp)
        defer { server.close() }
        let client = try await server.connect()
        let drive = CameraCommand.drive(.init(pan: 3, tilt: 1))
        try client.send(drive)
        try client.send(.stop)
        try await server.wait { server.packets.joined().count >= 18 }
        // Raw transport: old command completion, then a stop rejection.
        server.reply([0x90, 0x51, 0xFF, 0x90, 0x60, 0x03, 0xFF])
        try await Task.sleep(for: .milliseconds(480))
        let expected = try VISCA.payload(drive) + VISCA.payload(.stop) + VISCA.payload(.stop)
        XCTAssertEqual(Array(server.packets.joined()), expected)
        XCTAssertTrue(server.events.contains(.stopUnconfirmed))
        await client.shutdown()
    }

    @MainActor
    func testConfirmedStopAndNewMoveBothSuppressStaleRetry() async throws {
        let server = try LoopbackPeer(.udp)
        defer { server.close() }
        let client = try await server.connect()
        try client.send(.stop)
        try await server.wait { server.packets.count == 1 }
        server.reply([1, 17, 0, 3, 0, 0, 0, 0, 144, 81, 255])
        try await server.wait { server.events.contains(.reply(.completion(socket: 1))) }
        try client.send(.stopZoom)
        try client.send(.zoom(.tele, speed: 4))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(server.packets.count, 3)
        XCTAssertFalse(server.events.contains(.stopUnconfirmed))
        await client.shutdown()
        try await server.wait { server.packets.count >= 4 }
        XCTAssertEqual(server.packets[3], try VISCA.packet(.stopZoom, transport: .udp, sequence: 3))
    }

    @MainActor
    func testCombinedRawDatagramIsTwoReplies() async throws {
        let server = try LoopbackPeer(.udp)
        defer { server.close() }
        let client = try await server.connect(header: false)
        // UDP only binds the loopback peer when the first datagram arrives.
        try client.send(.inquiry(.panTilt))
        try await server.wait { !server.packets.isEmpty }
        server.reply([0x90, 0x41, 0xFF, 0x90, 0x51, 0xFF])
        try await server.wait {
            server.events.contains(.reply(.acknowledgement(socket: 1))) &&
            server.events.contains(.reply(.completion(socket: 1)))
        }
        await client.shutdown()
    }

    @MainActor
    func testTCPCloseReconnectsInsteadOfStayingDown() async throws {
        let server = try LoopbackPeer(.tcp)
        defer { server.close() }
        let client = try await server.connect(header: false)
        server.dropPeer()
        try await server.wait { server.events.contains(.reconnecting) }
        try await server.wait { client.isReady }
        let before = server.packets.joined().count
        try client.send(.inquiry(.panTilt))
        try await server.wait { server.packets.joined().count >= before + 5 }
        XCTAssertEqual(Array(server.packets.joined().suffix(5)), [0x81, 0x09, 0x06, 0x12, 0xFF])
        await client.shutdown()
        XCTAssertThrowsError(try client.send(.home))
    }
}
