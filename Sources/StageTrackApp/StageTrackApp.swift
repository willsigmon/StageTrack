import AppKit
import StageTrackCore
import SwiftUI

@main
enum StageTrackEntry {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--smoke-test") {
            // Run the built binary without opening a window, touching saved
            // settings, or connecting to a camera.
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    try await smokeTest()
                    print("StageTrack smoke test passed: offscreen SwiftUI, simulator, tracking, manual stop, teardown.")
                    exit(0)
                } catch {
                    print("StageTrack smoke test failed: \(error)")
                    exit(1)
                }
            }
            NSApplication.shared.run()
        } else {
            StageTrackApp.main()
        }
    }

    @MainActor
    private static func smokeTest() async throws {
        let console = OperatorConsole(store: nil)
        let host = NSHostingView(rootView: ConsoleView(console: console))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 848),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        console.start()
        let deadline = ContinuousClock.now + .seconds(6)
        while console.people.isEmpty, .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        guard let person = console.people.first, !console.tracking else { throw VideoError.preview }
        console.lock(at: person.center)
        console.toggleTracking()
        while console.velocity == .stopped, .now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        guard console.locked, console.tracking, console.velocity != .stopped else { throw CameraError.notReady }
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds),
              bitmap.pixelsWide >= 1300, bitmap.pixelsHigh >= 848 else { throw VideoError.preview }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        console.beginManual(.move(x: -1, y: 0))
        guard !console.tracking, console.velocity.pan < 0 else { throw CameraError.notReady }
        console.endManual()
        await console.shutdown()
        guard console.velocity == .stopped && console.frame == nil else { throw CameraError.notReady }
    }
}

struct StageTrackApp: App {
    @NSApplicationDelegateAdaptor(StageTrackDelegate.self) private var delegate

    var body: some Scene {
        Window("StageTrack", id: "control-room") {
            ConsoleView(console: delegate.console)
                .ignoresSafeArea(.container, edges: .top)
                .onAppear { delegate.console.start() }
        }
        .defaultSize(width: 1300, height: 848)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Camera") {
                Button(OperatorLabel.stopPTZ) { delegate.console.emergencyStop() }
                    .keyboardShortcut(.escape, modifiers: [])
                Button("Toggle tracking") { delegate.console.toggleTracking() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(!delegate.console.tracking && !delegate.console.canStart)
                Button("Return home") { delegate.console.home() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(!delegate.console.canRecall)
                Button("Autofocus") { delegate.console.focus(.automatic) }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!delegate.console.canControl)
                Divider()
                Button("Camera settings") { delegate.console.showPage(.camera) }
                    .keyboardShortcut(",", modifiers: .command)
                Button("Edit stage zone") { delegate.console.editZone(!delegate.console.editingZone) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class StageTrackDelegate: NSObject, NSApplicationDelegate {
    let console = OperatorConsole()
    private lazy var keyboard = Keyboard(console: console)
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        keyboard.install()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
    }

    @objc private func willSleep() {
        keyboard.releaseKeys()
        console.pause()
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Auto tracking must keep working when the operator switches to
        // ProPresenter; a held manual move must not.
        keyboard.releaseKeys()
        console.endManual()
        console.savingPreset = false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !quitting {
            quitting = true
            keyboard.remove()
            Task {
                await console.shutdown()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}
