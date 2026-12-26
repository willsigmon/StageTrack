import Foundation
import StageTrackCore
import XCTest
@testable import StageTrackApp

/// Operate the real console with a synthetic image, the in-memory controller
/// and a monotonic test clock. No persisted settings or camera connection.
final class OperatorFlowTests: XCTestCase {
    @MainActor
    func testChangingFramingRetainsVideoButRetiresThePreviousDetections() async throws {
        let console = OperatorConsole(store: nil)
        let renderer = SimulatorVideoSource()
        let head = try await renderer.preview(at: 0, pose: CameraPose(), framing: .head)
        console.accept(head)
        let person = try XCTUnwrap(console.people.first)
        console.lock(at: person.center)
        console.toggleTracking()
        console.settings.tracking.framing = .fullBody
        XCTAssertNotNil(console.frame)
        XCTAssertTrue(console.people.isEmpty)
        XCTAssertFalse(console.canStart)
        XCTAssertEqual(console.trackingDetail, "Updating framing")
        console.lock(at: person.center)
        console.toggleTracking()
        XCTAssertFalse(console.locked)
        XCTAssertFalse(console.tracking)
        let body = try await renderer.preview(at: 0, pose: CameraPose(), framing: .fullBody)
        console.accept(body)
        XCTAssertTrue(console.canStart)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.people, body.people)
        await console.shutdown()
    }

    @MainActor
    func testPresetSetupIsNotAShotAndCanBePreempted() async throws {
        let console = OperatorConsole(store: nil)
        let sample = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        console.accept(sample)
        console.choosePreset(3)
        XCTAssertNil(console.selectedPreset)
        XCTAssertEqual(console.trackingDetail, "Preparing preset 3")
        console.emergencyStop()
        XCTAssertNil(console.preparingPreset)
        XCTAssertNil(console.selectedPreset)
        console.choosePreset(4)
        console.toggleTracking()
        XCTAssertNil(console.preparingPreset)
        XCTAssertTrue(console.tracking)
        console.pause()
        console.choosePreset(5)
        let deadline = ContinuousClock.now + .seconds(2)
        while console.preparingPreset != nil, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(console.issued.contains(.preset(.recall, 3)))
        XCTAssertFalse(console.issued.contains(.preset(.recall, 4)))
        XCTAssertTrue(console.issued.contains(.preset(.recall, 5)))
        XCTAssertEqual(console.selectedPreset, 5)
        console.emergencyStop()
        XCTAssertNil(console.selectedPreset)
        await console.shutdown()
    }

    @MainActor
    func testColdStartLockHoldExpiryAndDeliberateRestart() async throws {
        var time = 10.0
        let console = OperatorConsole(store: nil, uptime: { time })
        XCTAssertTrue(console.simulator)
        XCTAssertFalse(console.canStart)
        XCTAssertEqual(console.trackingStatus, "Tracking paused")
        XCTAssertNil(console.announcement)
        console.settings.tracking.lostHold = 0.5
        let frame = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        let person = try XCTUnwrap(frame.people.first)
        func show(_ people: [Person], after seconds: Double = 0.1) {
            time += seconds
            console.accept(PreviewFrame(image: frame.image, people: people, receivedAt: time))
        }
        show([person])
        XCTAssertTrue(console.canStart)
        XCTAssertEqual(console.trackingDetail, "1 person in zone")
        XCTAssertTrue(console.issued.isEmpty)
        console.lock(at: person.center)
        XCTAssertEqual(console.target, person.box)
        XCTAssertEqual(console.targetAnchor, person.anchor)
        XCTAssertEqual(console.trackingDetail, "Simulated head")
        console.toggleTracking()
        show([person])
        show([])
        XCTAssertEqual(console.phase, .holding)
        XCTAssertEqual(console.velocity, .stopped)
        XCTAssertNil(console.targetAnchor)
        XCTAssertNotNil(console.target)
        XCTAssertEqual(console.trackingDetail, "Last known position")
        show([], after: 0.3)
        show([person], after: 0.25)
        XCTAssertEqual(console.phase, .lockLost)
        XCTAssertFalse(console.tracking)
        XCTAssertFalse(console.canStart)
        XCTAssertNotNil(console.announcement)
        console.toggleTracking()
        XCTAssertFalse(console.tracking)
        console.unlock()
        show([person])
        XCTAssertNil(console.target)
        XCTAssertEqual(console.velocity, .stopped)
        XCTAssertFalse(console.tracking)
        XCTAssertTrue(console.canStart)
        console.toggleTracking()
        show([person])
        XCTAssertEqual(console.phase, .following)
        XCTAssertTrue(console.tracking)
        await console.shutdown()
    }

    @MainActor
    func testTimingTransitionsAreFailClosedAndRecoverPaused() async throws {
        var time = 10.0
        let console = OperatorConsole(store: nil, uptime: { time })
        let sample = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        func deliver(_ stamp: Double) {
            console.accept(PreviewFrame(image: sample.image, people: sample.people, receivedAt: stamp))
        }
        deliver(time - 0.35)
        XCTAssertEqual(console.timing?.delayed, true)
        XCTAssertTrue(console.canStart, "An early warning isn't a new cutoff")
        console.toggleTracking()
        deliver(time - 0.25)
        XCTAssertEqual(console.timing?.delayed, true)
        deliver(time - 0.1)
        XCTAssertEqual(console.timing?.delayed, false)
        deliver(time - 0.2) // older, though not individually stale
        XCTAssertFalse(console.tracking)
        XCTAssertNil(console.frame)
        XCTAssertNil(console.timing)
        for bad in [time + 1, .nan, .infinity, -.infinity, time - 0.6] {
            deliver(bad)
            XCTAssertFalse(console.canStart)
            XCTAssertNil(console.frame)
        }
        deliver(time)
        XCTAssertTrue(console.canStart)
        XCTAssertFalse(console.tracking)
        time += 0.56
        console.toggleTracking()
        XCTAssertFalse(console.tracking, "Start must recheck age before the watchdog tick")
        await console.shutdown()
        deliver(time)
        XCTAssertNil(console.frame)
    }

    @MainActor
    func testInterruptedPresetAndRapidNavigationCannotReplayAnOldAction() async throws {
        let console = OperatorConsole(store: nil)
        let frame = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        console.accept(frame)
        for step in 0..<40 {
            console.showPage(step.isMultiple(of: 2) ? .controls : .camera)
            console.beginManual(.move(x: 1, y: 0))
            console.emergencyStop()
            console.endManual()
        }
        XCTAssertNil(console.manual)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.velocity, .stopped)
        console.choosePreset(2)
        await Task.yield()
        console.savingPreset = true
        console.checkFreshness(at: frame.receivedAt + 1)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(console.issued.contains(.preset(.recall, 2)))
        XCTAssertFalse(console.savingPreset)
        await console.shutdown()
    }

    @MainActor
    func testBadPresetAndConnectionInputsHaveNoSideEffects() async throws {
        let console = OperatorConsole(store: nil)
        let labels = console.settings.presetLabels
        for id in [Int.min, -1, 90, 95, 255, .max] {
            console.renamePreset(id, name: "Invalid")
            console.choosePreset(id)
            console.savingPreset = true
            console.choosePreset(id)
            XCTAssertNil(console.selectedPreset)
            XCTAssertFalse(console.savingPreset)
            XCTAssertNotNil(console.warning)
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(console.settings.presetLabels, labels)
        XCTAssertTrue(console.issued.isEmpty, "Not even a speed or sync command may precede rejection")
        console.draft.host = "127.0.0.1"
        console.draft.port = 0
        await console.testConnection()
        XCTAssertTrue(console.info.contains("VISCA port"))
        console.draft.port = 5678
        XCTAssertTrue(console.info.isEmpty)
        console.draft.stream = .custom
        console.draft.customURL = "rtsp://user:example@127.0.0.1/1"
        XCTAssertNotNil(console.connectionProblem)
        XCTAssertFalse(console.connectionProblem?.contains("example") == true)
        console.draft.customURL = "rtsp://127.0.0.1/1"
        XCTAssertNil(console.connectionProblem)
        await console.shutdown()
    }
}
