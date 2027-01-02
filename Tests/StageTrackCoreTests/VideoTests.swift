import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import StageTrackCore

final class VideoTests: XCTestCase {
    func testFFmpegCredentialsAreOnlyPassedOnStandardInput() throws {
        var config = CameraConfiguration()
        config.host = "camera.local"
        let url = try config.streamURL(login: StreamLogin(username: "a@b", password: "p:x@/% ' #"))
        XCTAssertFalse(FFmpeg.arguments.joined().contains("camera.local"))
        XCTAssertFalse(FFmpeg.arguments.joined().contains("a%40b"))
        let input = try XCTUnwrap(String(data: FFmpeg.input(url), encoding: .utf8))
        XCTAssertTrue(input.contains(url.absoluteString))
        XCTAssertThrowsError(try FFmpeg.input(URL(fileURLWithPath: "/")))
    }

    func testPipeStrideTruncatedTailAndImageConversion() throws {
        let pipe = Pipe()
        let pixels = Data([1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255, 10, 11, 12, 255])
        try pipe.fileHandleForWriting.write(contentsOf: pixels + Data([1, 2, 3, 4]))
        try pipe.fileHandleForWriting.close()
        let fd = pipe.fileHandleForReading.fileDescriptor
        let frame = try VideoFrame.read(from: fd, width: 2, height: 2)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(frame.pixelBuffer), kCVPixelFormatType_32BGRA)
        XCTAssertEqual(try pixel(frame, x: 0, y: 1), [7, 8, 9, 255])
        XCTAssertEqual(try pixel(frame, x: 1, y: 1), [10, 11, 12, 255])
        XCTAssertEqual(try frame.image().width, 2)
        XCTAssertThrowsError(try VideoFrame.read(from: fd, width: 2, height: 2)) {
            XCTAssertEqual($0 as? VideoError, .endOfStream)
        }
    }

    func testSimulatorGroundTruthMatchesPixelsAndCameraProjection() async throws {
        let source = SimulatorVideoSource()
        let (frame, people) = try await source.render(at: 0, pose: CameraPose(), upperBodyOnly: true)
        let subject = try XCTUnwrap(people.first)
        let px = Int(subject.box.midX * 960) - 6
        let crown = try pixel(frame, x: px, y: Int(subject.box.minY * 540) + 15)
        let reflection = try pixel(frame, x: px, y: 540 - Int(subject.box.minY * 540) - 15)
        XCTAssertLessThan(crown[1], 40, "Head must be inside the top-left-origin detection")
        XCTAssertGreaterThan(reflection[1], crown[1])
        let pose = CameraPose(pan: 0.1, tilt: 0.04, zoom: 1.1)
        let (_, moved) = try await source.render(at: 0, pose: pose, upperBodyOnly: true)
        let movedSubject = try XCTUnwrap(moved.first)
        XCTAssertEqual(movedSubject.box.midX, pose.project(subject.box).midX, accuracy: 1e-6)
        XCTAssertEqual(movedSubject.box.midY, pose.project(subject.box).midY, accuracy: 1e-6)
        let (_, full) = try await source.render(at: 3, pose: CameraPose(), upperBodyOnly: false)
        let fullSubject = try XCTUnwrap(full.first)
        XCTAssertGreaterThan(fullSubject.box.height, subject.box.height)
        XCTAssertNotEqual(fullSubject.box.midX, subject.box.midX)
        let (_, headPeople) = try await source.render(at: 0, pose: CameraPose(), framing: .head)
        let headSubject = try XCTUnwrap(headPeople.first)
        XCTAssertEqual(headSubject.anchor, .face)
        XCTAssertLessThan(headSubject.box.midY, subject.box.midY)
        XCTAssertLessThan(headSubject.box.height, subject.box.height)
    }

    func testVisionBothModesOnActualPixelBuffer() async throws {
        let renderer = SimulatorVideoSource()
        let (frame, _) = try await renderer.render(at: 0, pose: CameraPose(), upperBodyOnly: true)
        let detector = HumanDetector()
        for upperBody in [true, false] {
            let result = try await detector.analyze(frame, upperBodyOnly: upperBody)
            XCTAssertEqual(result.image.width, 960)
            XCTAssertEqual(result.image.height, 540)
            XCTAssertEqual(result.receivedAt, frame.receivedAt)
            let ane = await detector.selectedNeuralEngine
            print("Vision upperBodyOnly=\(upperBody) ANE selected=\(ane) observations=\(result.people.count)")
            // Do not assume that a particular Vision model recognizes artwork.
            for person in result.people {
                XCTAssertTrue((0...1).contains(person.center.x))
                XCTAssertTrue((0...1).contains(person.center.y))
            }
        }
        let headPass = try await detector.analyze(frame, framing: .head)
        XCTAssertEqual(headPass.image.width, 960)
        for person in headPass.people {
            XCTAssertTrue((0...1).contains(person.center.x))
            XCTAssertTrue((0...1).contains(person.center.y))
            XCTAssertLessThan(person.box.height, 0.5)
        }
    }

    func testBackoffCapAndStableReset() throws {
        var retry = ReconnectBackoff()
        XCTAssertEqual((0..<8).map { _ in retry.next(stable: false) }, [1, 2, 4, 8, 16, 30, 30, 30])
        XCTAssertEqual(retry.next(stable: true), 1)
        XCTAssertEqual(retry.next(stable: false), 2)
        let url = try XCTUnwrap(URL(string: "rtsp://127.0.0.1:554/2"))
        XCTAssertThrowsError(try FFmpegVideoSource(url: url, executable: nil)) {
            XCTAssertEqual($0 as? VideoError, .missingFFmpeg)
        }
        let missing = try XCTUnwrap(VideoError.missingFFmpeg.errorDescription)
        XCTAssertTrue(missing.contains("brew install ffmpeg"))
        XCTAssertFalse(missing.contains("/opt/homebrew/bin/ffmpeg"))
        let launch = try XCTUnwrap(VideoError.decoderLaunch.errorDescription)
        XCTAssertTrue(launch.contains("brew reinstall ffmpeg"))
    }

    func testDecoderLaunchFailureExitsWithoutRetryLoop() async throws {
        let url = try XCTUnwrap(URL(string: "rtsp://127.0.0.1/2"))
        let stream = try FFmpegVideoSource(url: url, executable: URL(fileURLWithPath: "/nonexistent/ffmpeg"))
        var failure: String?
        var retried = false
        for await event in stream.events() {
            if case .failed(let message) = event { failure = message }
            if case .reconnecting = event { retried = true }
        }
        await stream.stop()
        XCTAssertEqual(failure, VideoError.decoderLaunch.localizedDescription)
        XCTAssertFalse(retried)
    }

    func testClassifierHidesCredentialsAndNamesSetupFailures() {
        let secret = "s3cret-token"
        let url = "rtsp://operator:\(secret)@10.9.8.7:554/2"
        let samples: [(String, VideoError)] = [
            ("\(url)\nmethod DESCRIBE failed: 401 Unauthorized", .authentication),
            ("\(url) Server returned 403 Forbidden", .authentication),
            ("file '\(url)'\nmethod DESCRIBE failed: 404 Not Found", .streamNotFound),
            ("\(url)\nConnection to tcp://10.9.8.7:554 failed: Connection refused", .unreachable),
            ("\(url)\nCould not find codec parameters for stream 0", .unsupportedCodec),
            ("dyld[99]: Library not loaded: /usr/local/opt/x264/lib/libx264.dylib", .decoderLaunch),
            ("rtsp://user:401\(secret)@cam.local/2\nConnection refused", .unreachable),
            ("option timeout 4000000\n\(url)", .endOfStream),
            ("[tcp @ 0x7f8a401c00] Connection to tcp://10.9.8.7:554 failed: Connection refused", .unreachable),
            ("[tcp @ 0x7f8a403c00] Connection to tcp://10.9.8.7:554 failed: Connection refused", .unreachable),
            ("[tcp @ 0x7f8a404c00] Connection to tcp://10.9.8.7:554 failed: Connection refused", .unreachable),
            ("[rtsp @ 0x7f8a401c00] method DESCRIBE failed: 404", .streamNotFound),
            ("[rtsp @ 0x7f8a404c00] method DESCRIBE failed: 401", .authentication),
            ("Server returned 403", .authentication),
            ("[h264 @ 0x7f8a000c00] QP 401 out of range\n[h264 @ 0x7f8a000c00] QP 404 out of range", .endOfStream),
            ("[rtsp @ 0x7f8a000c00] method PLAY failed: 454 (Session Not Found)", .endOfStream),
        ]
        var messages: [String] = []
        for (sample, expected) in samples {
            let failure = StreamDiagnostics.classify(sample)
            XCTAssertEqual(failure, expected, sample)
            let message = failure.localizedDescription
            messages.append(message)
            XCTAssertFalse(message.contains(secret), message)
            XCTAssertFalse(message.contains("operator:"), message)
            XCTAssertFalse(message.contains("10.9.8.7"), message)
            XCTAssertFalse(message.localizedCaseInsensitiveContains("rtsp://"), message)
            let redacted = StreamDiagnostics.redact(sample)
            XCTAssertFalse(redacted.contains(secret), redacted)
            XCTAssertFalse(redacted.localizedCaseInsensitiveContains("rtsp://"), redacted)
        }
        let distinct: [VideoError] = [.authentication, .streamNotFound, .unreachable, .unsupportedCodec, .decoderLaunch]
        XCTAssertEqual(Set(distinct.map(\.localizedDescription)).count, distinct.count)
        XCTAssertEqual(StreamDiagnostics.classify(""), .endOfStream)
        XCTAssertFalse(messages.joined().contains(secret))
    }

    func testLocateSkipsUnlaunchableBinary() throws {
        let root = try temporaryScripts()
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = try scriptDirectory(root, "broken", """
        #!/bin/sh
        echo 'dyld: Library not loaded: /usr/local/opt/x264/lib/libx264.dylib' >&2
        exit 127
        """)
        let healthy = try scriptDirectory(root, "healthy", """
        #!/bin/sh
        exit 0
        """)
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let chosen = FFmpeg.locate(in: [broken.path, healthy.path])
        XCTAssertEqual(chosen?.resolvingSymlinksInPath().path,
                       healthy.appendingPathComponent("ffmpeg").resolvingSymlinksInPath().path)
        XCTAssertEqual(FFmpeg.lookup(in: [broken.path]), .unlaunchable)
        XCTAssertNil(FFmpeg.locate(in: [broken.path]))
        XCTAssertEqual(FFmpeg.lookup(in: [empty.path]), .missing)
        XCTAssertNil(FFmpeg.locate(in: [empty.path]))
        if case .found(let url) = FFmpeg.lookup(in: [healthy.path, broken.path]) {
            XCTAssertEqual(url.resolvingSymlinksInPath().path,
                           healthy.appendingPathComponent("ffmpeg").resolvingSymlinksInPath().path)
        } else {
            XCTFail("Working FFmpeg should be selected")
        }
    }

    func testBrokenAndCredentialedDecoderDoesNotLoopAsVideoLoss() async throws {
        let secret = "s3cret-token"
        let address = "rtsp://operator:\(secret)@10.9.8.7:554/2"
        let url = try XCTUnwrap(URL(string: address))
        let cases: [(String, VideoError, Bool)] = [
            ("", .decoderLaunch, true),
            ("dyld: Library not loaded: /usr/local/opt/x264/lib/libx264.dylib", .decoderLaunch, true),
            ("method DESCRIBE failed: 401 Unauthorized", .authentication, true),
            ("method DESCRIBE failed: 404 Not Found", .streamNotFound, true),
            ("Could not find codec parameters for stream 0", .unsupportedCodec, true),
            ("Connection to tcp://10.9.8.7:554 failed: Connection refused", .unreachable, false),
            // A camera that drops the handshake or is busy is not a broken decoder.
            ("[in#0 @ 0x7b21014000] Impossible to open '\(address)'\n" +
             "Error opening input files: Invalid data found when processing input", .endOfStream, false),
            ("[rtsp @ 0x7a55414280] method DESCRIBE failed: 503 (Service Unavailable)\n" +
             "Error opening input files: Server returned 5XX Server Error reply", .endOfStream, false),
            ("[rtsp @ 0x7771400280] method SETUP failed: 453 (Not Enough Bandwidth)", .endOfStream, false),
            ("[vf#0:0 @ 0x7546834000] Cannot determine format of input 0:0 after EOF", .endOfStream, false),
            ("[h264 @ 0x7f8a000c00] non-existing PPS 0 referenced\n[h264 @ 0x7f8a000c00] no frame!", .endOfStream, false),
            ("[vist#0:0/h264 @ 0x7f8a000c00] [dec:h264 @ 0x7f8a000d00] Error submitting packet", .endOfStream, false),
            ("[concat @ 0x7b21014000] Impossible to open '\(address)'\n" +
             "Error opening input files: Protocol not found", .decoderLaunch, true),
            ("[rtsp @ 0x748d808280] method OPTIONS failed: 401 (Unauthorized)\n" +
             "[in#0 @ 0x748d808000] Impossible to open '\(address)'", .authentication, true),
        ]
        for (line, expected, stops) in cases {
            let root = try temporaryScripts()
            defer { try? FileManager.default.removeItem(at: root) }
            let directory = try scriptDirectory(root, "bin", decoderScript(line))
            let executable = directory.appendingPathComponent("ffmpeg")
            let source = try FFmpegVideoSource(url: url, executable: executable)
            let events = await collectEvents(from: source)
            let shown = events.map(eventText).joined(separator: "\n")
            XCTAssertFalse(shown.contains(secret), shown)
            XCTAssertFalse(shown.contains("operator:"), shown)
            XCTAssertFalse(shown.contains("10.9.8.7"), shown)
            XCTAssertFalse(shown.localizedCaseInsensitiveContains("rtsp://"), shown)
            let messages = events.compactMap(operatorMessage)
            XCTAssertEqual(messages, [expected.localizedDescription], shown)
            let retried = events.contains { if case .reconnecting = $0 { return true } else { return false } }
            XCTAssertEqual(retried, !stops, shown)
        }
    }

    @MainActor
    func testMockPresetsZoomFocusAndShutdown() async throws {
        let camera = MockCameraController()
        try camera.send(.drive(.init(pan: -4, tilt: 3)))
        try camera.send(.zoom(.tele, speed: 2))
        camera.advance(seconds: 0.8)
        let pose = camera.pose
        XCTAssertGreaterThan(pose.zoom, 1)
        XCTAssertLessThan(pose.pan, 0)
        XCTAssertGreaterThan(pose.tilt, 0)
        try camera.send(.preset(.set, 89))
        try camera.send(.home)
        XCTAssertEqual(camera.pose, CameraPose())
        try camera.send(.preset(.recall, 89))
        XCTAssertEqual(camera.pose, pose)
        try camera.send(.preset(.clear, 89))
        try camera.send(.home)
        try camera.send(.preset(.recall, 89))
        XCTAssertEqual(camera.pose, CameraPose())
        try camera.send(.focus(.manual))
        XCTAssertEqual(camera.focus, .manual)
        try camera.send(.drive(.init(pan: 1, tilt: 1)))
        try camera.send(.zoom(.wide, speed: 0))
        await camera.shutdown()
        XCTAssertEqual(camera.velocity, .stopped)
        XCTAssertEqual(camera.zoomRate, 0)
    }
}

private func temporaryScripts() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("stagetrack-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func scriptDirectory(_ root: URL, _ name: String, _ script: String) throws -> URL {
    let directory = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("ffmpeg")
    try Data(script.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    return directory
}

private func decoderScript(_ line: String) -> String {
    if line.isEmpty { return "#!/bin/sh\nexit 127\n" }
    let quoted = "'" + line.replacingOccurrences(of: "'", with: "'\\''") + "'"
    // The diagnostic must go to stderr. printf without a redirect writes the
    // line to stdout, which the frame reader discards as a short stream.
    return "#!/bin/sh\ncat >&2\nprintf '%s\\n' \(quoted) >&2\nexit 1\n"
}

private func collectEvents(from source: FFmpegVideoSource) async -> [VideoEvent] {
    let events = await withTaskGroup(of: [VideoEvent].self) { group in
        group.addTask {
            var events: [VideoEvent] = []
            for await event in source.events() {
                events.append(event)
                switch event {
                case .failed:
                    return events
                case .reconnecting:
                    source.cancel()
                    return events
                case .connecting, .frame:
                    if events.count > 8 {
                        source.cancel()
                        return events
                    }
                }
            }
            return events
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            source.cancel()
            return []
        }
        let first = await group.next() ?? []
        group.cancelAll()
        return first
    }
    await source.stop()
    return events
}

private func eventText(_ event: VideoEvent) -> String {
    switch event {
    case .connecting:
        return "connecting"
    case .frame:
        return "frame"
    case .reconnecting(let seconds, let reason):
        return "reconnecting \(seconds) \(reason)"
    case .failed(let message):
        return "failed \(message)"
    }
}

private func operatorMessage(_ event: VideoEvent) -> String? {
    switch event {
    case .failed(let message):
        return message
    case .reconnecting(_, let reason):
        return reason
    case .connecting, .frame:
        return nil
    }
}

private func pixel(_ frame: VideoFrame, x: Int, y: Int) throws -> [UInt8] {
    let buffer = frame.pixelBuffer
    guard x >= 0, y >= 0, x < CVPixelBufferGetWidth(buffer), y < CVPixelBufferGetHeight(buffer),
          CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw VideoError.pixelBuffer }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
    return Array(Data(bytes: base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4), count: 4))
}
