import AppKit
import StageTrackCore
import SwiftUI
import XCTest
@testable import StageTrackApp

final class ConsoleTests: XCTestCase {
    @MainActor
    private func preview(_ console: OperatorConsole) async throws -> PreviewFrame {
        let frame = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), upperBodyOnly: true)
        console.accept(frame)
        return frame
    }

    @MainActor
    func testStartsPausedAndManualOverrideHasPriority() async throws {
        let console = OperatorConsole(store: nil)
        XCTAssertTrue(console.simulator)
        XCTAssertFalse(console.tracking)
        let frame = try await preview(console)
        let person = try XCTUnwrap(frame.people.first)
        console.lock(at: person.center)
        XCTAssertTrue(console.locked)
        XCTAssertFalse(console.tracking)
        console.toggleTracking()
        console.accept(frame)
        XCTAssertTrue(console.tracking)
        XCTAssertGreaterThan(console.velocity.pan, 0)
        console.beginManual(.move(x: -1, y: 1))
        XCTAssertFalse(console.tracking)
        XCTAssertFalse(console.locked)
        XCTAssertLessThan(console.velocity.pan, 0)
        XCTAssertGreaterThan(console.velocity.tilt, 0)
        console.accept(frame)
        XCTAssertLessThan(console.velocity.pan, 0)
        console.endManual()
        XCTAssertEqual(console.velocity, .stopped)
        XCTAssertFalse(console.tracking)
        console.accept(frame)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.velocity, .stopped)
        console.toggleTracking()
        console.beginManual(.zoom(.wide))
        XCTAssertFalse(console.tracking)
        console.emergencyStop()
        XCTAssertNil(console.manual)
        await console.shutdown()
    }

    @MainActor
    func testVideoStallPausesAndGoodFrameDoesNotSilentlyRestart() async throws {
        let console = OperatorConsole(store: nil)
        let frame = try await preview(console)
        console.toggleTracking()
        console.accept(frame)
        console.checkFreshness(at: frame.receivedAt + 0.60)
        XCTAssertFalse(console.tracking)
        XCTAssertNil(console.frame)
        XCTAssertEqual(console.velocity, .stopped)
        _ = try await preview(console)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.velocity, .stopped)
    }

    @MainActor
    func testPresetsAreOneShotAndEditingPauses() async throws {
        let console = OperatorConsole(store: nil)
        _ = try await preview(console)
        console.toggleTracking()
        console.savingPreset = true
        console.choosePreset(4)
        XCTAssertFalse(console.savingPreset)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.selectedPreset, 4)
        console.renamePreset(4, name: "Lectern")
        XCTAssertEqual(console.settings.presetLabels[3], "Lectern")
        console.toggleTracking()
        console.editZone(true)
        XCTAssertFalse(console.tracking)
        XCTAssertEqual(console.inspector, .zone)
        XCTAssertFalse(console.canStart)
        console.toggleTracking()
        XCTAssertFalse(console.tracking)
        XCTAssertTrue(console.editingZone)
        console.editZone(false)
        console.toggleTracking()
        XCTAssertTrue(console.tracking)
        console.home()
        XCTAssertFalse(console.tracking)
        await console.shutdown()
    }

    @MainActor
    func testNativeKeyboardNavigationDoesNotOperateTheCamera() {
        _ = NSApplication.shared
        let button = NSButton()
        XCTAssertTrue(Keyboard.controlOwnsKey(49, responder: button))
        XCTAssertTrue(Keyboard.controlOwnsKey(124, responder: NSSegmentedControl()))
        XCTAssertTrue(Keyboard.controlOwnsKey(126, responder: NSSlider()))
        XCTAssertTrue(Keyboard.controlOwnsKey(0, responder: NSTextField()))
        XCTAssertFalse(Keyboard.controlOwnsKey(53, responder: button))
        XCTAssertFalse(Keyboard.controlOwnsKey(49, responder: nil))
    }

    @MainActor
    func testKeyboardChordsReleaseAndInputProtection() async throws {
        let console = OperatorConsole(store: nil)
        _ = try await preview(console)
        let keys = Keyboard(console: console)
        func key(_ code: UInt16, _ characters: String, _ type: NSEvent.EventType = .keyDown,
                 protected: Bool = false, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> Bool {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                        windowNumber: 0, context: nil, characters: characters,
                                        charactersIgnoringModifiers: characters, isARepeat: repeatKey, keyCode: code)!
            return keys.handle(event, protected: protected)
        }
        XCTAssertFalse(key(49, " ", protected: true))
        XCTAssertFalse(key(0, "a", modifiers: .command))
        XCTAssertTrue(key(49, " "))
        XCTAssertTrue(key(49, " ", repeatKey: true))
        XCTAssertTrue(console.tracking)
        XCTAssertTrue(key(13, "w"))
        XCTAssertFalse(console.tracking)
        XCTAssertGreaterThan(console.velocity.tilt, 0)
        XCTAssertTrue(key(124, ""))
        XCTAssertGreaterThan(console.velocity.pan, 0)
        XCTAssertGreaterThan(console.velocity.tilt, 0)
        XCTAssertTrue(key(13, "w", .keyUp, protected: true))
        XCTAssertEqual(console.velocity.tilt, 0)
        XCTAssertTrue(key(124, "", .keyUp))
        XCTAssertEqual(console.velocity, .stopped)
        XCTAssertTrue(key(24, "+"))
        XCTAssertEqual(console.manual, .zoom(.tele))
        keys.releaseKeys()
        XCTAssertNil(console.manual)
        XCTAssertFalse(key(0, "a", protected: true))
    }

    @MainActor
    func testKeyReleaseDoesNotRearmAfterStallOrEmergencyStop() async throws {
        let console = OperatorConsole(store: nil)
        let keys = Keyboard(console: console)
        func key(_ code: UInt16, _ chars: String, _ type: NSEvent.EventType = .keyDown) {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            _ = keys.handle(event, protected: false)
        }
        let frame = try await preview(console)
        key(13, "w")
        key(2, "d")
        console.checkFreshness(at: frame.receivedAt + 0.6)
        _ = try await preview(console)
        key(2, "d", .keyUp)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)
        key(13, "w")
        key(2, "d")
        console.emergencyStop()
        key(2, "d", .keyUp)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)

        // Opposing keys have no current jog but are still held. Losing video
        // must invalidate them too, not just keys that commanded motion.
        key(13, "w")
        key(1, "s")
        XCTAssertNil(console.manual)
        let latest = try XCTUnwrap(console.frame)
        console.checkFreshness(at: latest.receivedAt + 0.6)
        _ = try await preview(console)
        key(1, "s", .keyUp)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)
        await console.shutdown()
    }

    @MainActor
    func testStaleNudgeCannotStopANewHoldInSameDirection() async throws {
        let console = OperatorConsole(store: nil)
        let jog = Jog.move(x: 1, y: 0)
        console.nudge(jog)
        console.endManual()
        console.beginManual(jog)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(console.manual, jog)
        XCTAssertGreaterThan(console.velocity.pan, 0)
        await console.shutdown()
    }

    @MainActor
    func testRelaunchRestoresSettingsButNeverConnectsOrOverwritesCorruptJSON() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appending(path: ".build/qa/relaunch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appending(path: "settings.json"))
        var prior = AppSettings()
        prior.camera.host = "camera.local"
        prior.camera.port = 52381
        prior.zone.left = 0.17
        prior.tracking.maxPan = 6
        try store.save(prior)
        let session = OperatorConsole(store: store)
        XCTAssertEqual(session.settings, prior)
        XCTAssertEqual(session.draft, prior.camera)
        XCTAssertTrue(session.simulator)
        XCTAssertFalse(session.tracking)
        session.login = StreamLogin(username: "test", password: "not-saved")
        session.renamePreset(3, name: "Piano")
        session.settings.tracking.headroom = 0.12
        session.settings.overlays.zone = false
        await session.shutdown()
        let restored = OperatorConsole(store: store)
        XCTAssertTrue(restored.simulator)
        XCTAssertFalse(restored.tracking)
        XCTAssertTrue(restored.login.password.isEmpty)
        XCTAssertEqual(restored.settings.presetLabels[2], "Piano")
        XCTAssertEqual(restored.settings.tracking.headroom, 0.12)
        XCTAssertEqual(restored.settings.zone, prior.zone)
        XCTAssertFalse(restored.settings.overlays.zone)
        await restored.shutdown()
        let saved = try Data(contentsOf: store.url)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("not-saved"))
        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let original = Data("incomplete configuration".utf8)
        try original.write(to: store.url)
        let recovery = OperatorConsole(store: store)
        XCTAssertNotNil(recovery.warning)
        XCTAssertEqual(recovery.settings, AppSettings())
        recovery.settings.tracking.smoothing = 0.35
        await recovery.shutdown()
        XCTAssertEqual(try Data(contentsOf: store.url), original)
    }

    @MainActor
    func testLoginClearsWhenStreamHostChangesAndSaveDisarmsOnStop() async throws {
        let console = OperatorConsole(store: nil)
        console.draft.host = "cam.local"
        console.login = StreamLogin(username: "test", password: "example")
        console.draft.stream = .main
        XCTAssertFalse(console.login.username.isEmpty)
        console.draft.host = "elsewhere.local"
        XCTAssertEqual(console.login, StreamLogin())
        console.draft.stream = .custom
        console.draft.customURL = "rtsp://one.local/1"
        console.login = StreamLogin(username: "local", password: "example")
        console.draft.customURL = "rtsp://two.local/1"
        XCTAssertEqual(console.login, StreamLogin())
        console.savingPreset = true
        console.home()
        XCTAssertFalse(console.savingPreset)
        console.savingPreset = true
        console.emergencyStop()
        XCTAssertFalse(console.savingPreset)
        await console.shutdown()
    }

    @MainActor
    func testStaleFramesNeverRearmMotionEvenIfWatchdogIsLate() async throws {
        let console = OperatorConsole(store: nil)
        let frame = try await preview(console)
        console.toggleTracking()
        console.accept(frame)
        XCTAssertGreaterThan(console.velocity.pan, 0)
        let stale = PreviewFrame(image: frame.image, people: frame.people, receivedAt: frame.receivedAt - 1)
        console.accept(stale)
        XCTAssertFalse(console.tracking)
        XCTAssertNil(console.frame)
        XCTAssertEqual(console.velocity, .stopped)
        console.accept(frame)
        XCTAssertFalse(console.tracking)
        XCTAssertFalse(console.locked)
        await console.shutdown()
    }

    func testSmallZoneUsesNearestHandleInCompactWindow() {
        let g = PreviewGeometry(available: CGSize(width: 366, height: 206))
        let zone = StageZone(left: 0.2, right: 0.25, top: 0.3, bottom: 0.35)
        let box = g.rect(zone.rect)
        let result = g.adjusted(zone, from: CGPoint(x: box.maxX, y: box.maxY),
                                to: CGPoint(x: 183, y: 103))
        XCTAssertEqual(result.left, zone.left)
        XCTAssertEqual(result.top, zone.top)
        XCTAssertEqual(result.right, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.bottom, 0.5, accuracy: 0.001)
    }

    func testLetterboxingAndStageDrag() {
        let g = PreviewGeometry(available: CGSize(width: 1280, height: 540))
        XCTAssertEqual(g.size, CGSize(width: 960, height: 540))
        XCTAssertEqual(g.point(CGPoint(x: 480, y: 270)), CGPoint(x: 0.5, y: 0.5))
        let start = StageZone(left: 0.1, right: 0.8, top: 0.1, bottom: 0.8)
        let resized = g.adjusted(start, from: CGPoint(x: 96, y: 54), to: CGPoint(x: 192, y: 108))
        XCTAssertEqual(resized.left, 0.2, accuracy: 0.001)
        XCTAssertEqual(resized.top, 0.2, accuracy: 0.001)
        XCTAssertEqual(resized.right, start.right)
        let moved = g.adjusted(start, from: CGPoint(x: 480, y: 270), to: CGPoint(x: -40, y: -100))
        XCTAssertEqual(moved.rect.width, start.rect.width, accuracy: 0.0001)
        XCTAssertEqual(moved.rect.origin, .zero)
    }

    func testVISCATimeoutCopyMatchesTransport() {
        var udpCamera = CameraConfiguration()
        udpCamera.select(.udp)
        let udp = OperatorConsole.viscaTimeoutMessage(for: udpCamera)
        let tcp = OperatorConsole.viscaTimeoutMessage(for: CameraConfiguration())
        XCTAssertTrue(udp.contains("1259"))
        XCTAssertTrue(udp.localizedCaseInsensitiveContains("header"))
        XCTAssertTrue(tcp.contains("5678"))
        XCTAssertFalse(tcp.localizedCaseInsensitiveContains("udp"))
        XCTAssertFalse(tcp.localizedCaseInsensitiveContains("framing"))
        var generic = CameraConfiguration()
        generic.select(.autoGeneric)
        XCTAssertEqual(OperatorConsole.viscaTimeoutMessage(for: generic),
                       "No VISCA reply. Check the UDP port and framing.")
    }

    @MainActor
    func testPresetWideFallbackStaysOptIn() {
        let console = OperatorConsole(store: nil)
        XCTAssertFalse(console.settings.tracking.fallbackEnabled)
        console.useAsWideFallback(5)
        XCTAssertEqual(console.settings.tracking.fallbackPreset, 5)
        XCTAssertFalse(console.settings.tracking.fallbackEnabled)
        console.settings.tracking.fallbackEnabled = true
        console.useAsWideFallback(2)
        XCTAssertEqual(console.settings.tracking.fallbackPreset, 2)
        XCTAssertTrue(console.settings.tracking.fallbackEnabled)
    }

    @MainActor
    func testPT12XMenuKeepsCustomTuningAndCeilingInvert() {
        let console = OperatorConsole(store: nil)
        XCTAssertEqual(console.draft.generation, .pt12xSdiWhG2)
        XCTAssertEqual(console.settings.camera.transport, .tcp)
        XCTAssertEqual(console.settings.camera.port, 5678)
        XCTAssertFalse(console.settings.tracking.fallbackEnabled)
        console.useAsWideFallback(200)
        XCTAssertEqual(console.settings.tracking.fallbackPreset, 200)
        XCTAssertFalse(console.settings.tracking.fallbackEnabled)
        console.settings.tracking.maxPan = 3
        console.selectGeneration(.autoGeneric)
        XCTAssertEqual(console.settings.camera.generation, .autoGeneric)
        XCTAssertEqual(console.settings.camera.transport, .udp)
        XCTAssertEqual(console.settings.camera.port, 1259)
        XCTAssertTrue(console.settings.camera.udpHeader)
        XCTAssertEqual(console.settings.tracking.maxPan, 3)
        XCTAssertEqual(console.settings.tracking.fallbackPreset, 89)
        XCTAssertEqual(console.settings.zone, StageZone())
        console.setInvertPanTilt(true)
        XCTAssertTrue(console.draft.invertPanTilt)
        XCTAssertTrue(console.settings.camera.invertPanTilt)
        console.selectGeneration(.pt12xSdiWhG2)
        XCTAssertEqual(console.settings.camera.transport, .tcp)
        XCTAssertEqual(console.settings.camera.port, 5678)
        XCTAssertFalse(console.settings.camera.udpHeader)
        XCTAssertTrue(console.settings.camera.invertPanTilt)
        XCTAssertEqual(console.settings.tracking.maxPan, 3)
        XCTAssertEqual(console.draft.generation.defaults.mainPath, "/1")
        XCTAssertEqual(console.draft.generation.defaults.subPath, "/2")
    }

    func testStopControlNameIsStopPTZ() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let menu = try String(contentsOf: root.appending(path: "Sources/StageTrackApp/StageTrackApp.swift"))
        let transport = try String(contentsOf: root.appending(path: "Sources/StageTrackApp/ConsoleView.swift"))
        let deck = try String(contentsOf: root.appending(path: "Sources/StageTrackApp/ControlDeck.swift"))
        XCTAssertFalse(menu.contains("Stop all motion"))
        XCTAssertFalse(transport.contains("Stop all motion"))
        XCTAssertTrue(menu.contains("OperatorLabel.stopPTZ"))
        XCTAssertTrue(transport.contains("OperatorLabel.stopPTZ"))
        XCTAssertEqual(OperatorLabel.stopPTZ, "Stop PTZ")
        XCTAssertTrue(deck.contains("useAsWideFallback"))
        XCTAssertFalse(deck.contains("fallbackEnabled = true"))
        XCTAssertTrue(deck.contains("Autofocus"))
    }

    @MainActor
    func testPresetRecallKeepsAutofocusAndSkipsReservedSlots() async throws {
        let console = OperatorConsole(store: nil)
        XCTAssertTrue(console.settings.camera.keepAutofocus)
        XCTAssertEqual(console.settings.camera.presetSpeed, 7)
        XCTAssertEqual(console.settings.tracking.framing, .head)
        console.focus(.automatic)
        XCTAssertEqual(console.issued.last, .focus(.automatic))
        let blocked = OperatorConsole(store: nil)
        blocked.choosePreset(90)
        XCTAssertTrue(blocked.warning?.contains("Home") == true)
        XCTAssertTrue(blocked.issued.isEmpty)
        console.choosePreset(3)
        try await Task.sleep(for: .milliseconds(2_000))
        let recall = console.issued.drop { command in
            if case .focus = command { return true }
            return false
        }
        XCTAssertEqual(Array(recall.prefix(4)), [
            .motionSyncSpeed(7), .motionSync(true), .presetSpeed(7), .preset(.recall, 3),
        ])
        XCTAssertEqual(console.issued.filter {
            if case .focus(.unlock) = $0 { return true }
            return false
        }.count, 1)
        XCTAssertGreaterThanOrEqual(console.issued.filter {
            if case .focus(.automatic) = $0 { return true }
            return false
        }.count, 2)
        let quiet = OperatorConsole(store: nil)
        quiet.setKeepAutofocus(false)
        quiet.setPresetSpeed(6)
        quiet.choosePreset(2)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(quiet.issued.first, .motionSyncSpeed(6))
        XCTAssertFalse(quiet.issued.contains { if case .focus = $0 { return true }; return false })
        await console.shutdown()
        await quiet.shutdown()
    }
}
