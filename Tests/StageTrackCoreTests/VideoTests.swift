import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import StageTrackCore

final class VideoTests: XCTestCase {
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
        let head = try pixel(frame, x: px, y: Int(subject.box.minY * 540) + 15)
        let reflection = try pixel(frame, x: px, y: 540 - Int(subject.box.minY * 540) - 15)
        XCTAssertLessThan(head[1], 40, "Head must be inside the top-left-origin detection")
        XCTAssertGreaterThan(reflection[1], head[1])
        let pose = CameraPose(pan: 0.1, tilt: 0.04, zoom: 1.1)
        let (_, moved) = try await source.render(at: 0, pose: pose, upperBodyOnly: true)
        let movedSubject = try XCTUnwrap(moved.first)
        XCTAssertEqual(movedSubject.box.midX, pose.project(subject.box).midX, accuracy: 1e-6)
        XCTAssertEqual(movedSubject.box.midY, pose.project(subject.box).midY, accuracy: 1e-6)
        let (_, full) = try await source.render(at: 3, pose: CameraPose(), upperBodyOnly: false)
        let fullSubject = try XCTUnwrap(full.first)
        XCTAssertGreaterThan(fullSubject.box.height, subject.box.height)
        XCTAssertNotEqual(fullSubject.box.midX, subject.box.midX)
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
    }

    func testDecoderLaunchFailureExitsWithoutRetryLoop() async throws {
        let url = try XCTUnwrap(URL(string: "rtsp://127.0.0.1/2"))
        let stream = try FFmpegVideoSource(url: url, executable: URL(fileURLWithPath: "/nonexistent/ffmpeg"))
        var failure: String?
        for await event in stream.events() {
            if case .failed(let message) = event { failure = message }
        }
        await stream.stop()
        XCTAssertEqual(failure, VideoError.decoderLaunch.localizedDescription)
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

private func pixel(_ frame: VideoFrame, x: Int, y: Int) throws -> [UInt8] {
    let buffer = frame.pixelBuffer
    guard x >= 0, y >= 0, x < CVPixelBufferGetWidth(buffer), y < CVPixelBufferGetHeight(buffer),
          CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw VideoError.pixelBuffer }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
    return Array(Data(bytes: base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4), count: 4))
}
