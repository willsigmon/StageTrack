import AppKit
import StageTrackCore
import SwiftUI
import XCTest
@testable import StageTrackApp

final class RenderTests: XCTestCase {
    /// Render real SwiftUI/AppKit controls without activating a visible window.
    /// Set STAGETRACK_SNAPSHOTS=1 to retain PNGs under the package's .build/qa.
    @MainActor
    func testOffscreenControlRoom() async throws {
        _ = NSApplication.shared
        let console = OperatorConsole(store: nil)
        console.start()
        let deadline = ContinuousClock.now + .seconds(5)
        while console.fps == 0, .now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertGreaterThan(console.fps, 0)
        let host = NSHostingView(rootView: ConsoleView(console: console).ignoresSafeArea(.container, edges: .top))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 848),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let save = ProcessInfo.processInfo.environment["STAGETRACK_SNAPSHOTS"] == "1"

        func capture(_ name: String, width: Double = 1300, height: Double = 848) async throws {
            // The native title bar still contributes a safe area to AppKit's
            // minimum fitting size, even with full-size content behind it.
            let fullHeight = max(height, Desk.minHeight + host.safeAreaInsets.top)
            window.setContentSize(NSSize(width: width, height: fullHeight))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(110))
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, width + 1)
            XCTAssertLessThanOrEqual(host.fittingSize.height, fullHeight + 1)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            XCTAssertGreaterThanOrEqual(rep.pixelsWide, Int(width))
            XCTAssertGreaterThanOrEqual(rep.pixelsHigh, Int(height))
            if save {
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
                let dir = root.appending(path: ".build/qa")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: dir.appending(path: "\(name).png"))
            }
        }
        try await capture("paused")
        console.lock(at: try XCTUnwrap(console.people.first).center)
        console.toggleTracking()
        try await capture("tracking")
        console.editZone(true)
        try await capture("zone", width: Desk.sidebarThreshold, height: Desk.minHeight)
        console.showPage(.camera)
        try await capture("camera", width: 1200, height: 820)
        console.inspectorVisible = false
        try await capture("wide", width: 1440, height: 900)
        console.showPage(.controls)
        try await capture("narrow", width: Desk.minWidth, height: 844)
        console.lock(at: try XCTUnwrap(console.people.first).center)
        try await capture("narrow-lock", width: Desk.minWidth, height: 844)
        console.editZone(true)
        try await capture("narrow-zone", width: Desk.minWidth, height: Desk.minHeight)
        console.showPage(.tracking)
        console.settings.tracking.fallbackEnabled = true
        try await capture("narrow-tuning", width: Desk.minWidth, height: 760)
        console.showPage(.camera)
        console.draft.select(CameraGeneration.ptzOpticsG3Move)
        console.draft.host = "192.0.2.1"
        console.draft.stream = .custom
        try await capture("narrow-camera", width: 780, height: 720)
        try await capture("camera-configured", width: 1300, height: 848)
        await console.shutdown()

        // Use deterministic observations, independent of renderer cadence.
        // Simulate a slow local frame, a hold, expiry, and simultaneous faults.
        var time = 10.0
        let demo = OperatorConsole(store: nil, uptime: { time })
        host.rootView = ConsoleView(console: demo).ignoresSafeArea(.container, edges: .top)
        demo.settings.tracking.lostHold = 0.5
        let sample = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        let subject = try XCTUnwrap(sample.people.first)
        demo.accept(PreviewFrame(image: sample.image, people: [subject], receivedAt: time - 0.35))
        demo.lock(at: subject.center)
        demo.toggleTracking()
        try await capture("narrow-slow", width: Desk.minWidth, height: Desk.minHeight)
        demo.accept(PreviewFrame(image: sample.image, people: [], receivedAt: time))
        XCTAssertEqual(demo.phase, .holding)
        try await capture("hold")
        time += 0.5
        demo.accept(PreviewFrame(image: sample.image, people: [subject], receivedAt: time))
        XCTAssertEqual(demo.phase, .lockLost)
        demo.settings.overlays.telemetry = false
        try await capture("narrow-expired", width: Desk.minWidth, height: Desk.minHeight)
        demo.checkFreshness(at: time + 1)
        demo.showWarning("Stop not confirmed. Verify motion at the camera before continuing.")
        try await capture("narrow-stall", width: Desk.minWidth, height: Desk.minHeight)
        await demo.shutdown()
    }
}
