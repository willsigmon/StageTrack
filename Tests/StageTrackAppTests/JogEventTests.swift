import AppKit
import SwiftUI
import XCTest
@testable import StageTrackApp

final class JogEventTests: XCTestCase {
    /// Hit-test the actual deck, then dispatch to the resulting AppKit view.
    /// An unordered window cannot route via NSWindow.sendEvent. The events
    /// never enter the global event queue or move the system pointer.
    @MainActor
    func testPointerReleaseStopsAndEscapeCannotRearmHeldPad() async throws {
        _ = NSApplication.shared
        let console = OperatorConsole(store: nil)
        let bounds = NSRect(x: 0, y: 0, width: 780, height: 190)
        let view = NSHostingView(rootView: ControlDeck(console: console))
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        var serial = 0
        var pressed: NSView?
        func mouse(_ type: NSEvent.EventType, x: Double = 142, y: Double = 85) async throws {
            serial += 1
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: serial, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
            switch type {
            case .leftMouseDown:
                pressed = try XCTUnwrap(view.hitTest(event.locationInWindow))
                pressed?.mouseDown(with: event)
            case .leftMouseDragged: pressed?.mouseDragged(with: event)
            case .leftMouseUp:
                pressed?.mouseUp(with: event)
                pressed = nil
            default: XCTFail("Unexpected input")
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        try await mouse(.leftMouseDown)
        XCTAssertEqual(console.manual, .move(x: 1, y: 0))
        try await mouse(.leftMouseUp)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)

        try await mouse(.leftMouseDown)
        XCTAssertEqual(console.manual, .move(x: 1, y: 0))
        console.emergencyStop()
        try await mouse(.leftMouseDragged, x: 145)
        try await mouse(.leftMouseUp, x: 145)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)
        // Drag out of the zoom button. Returning while held must not restart it.
        try await mouse(.leftMouseDown, x: 225, y: 127)
        XCTAssertEqual(console.manual, .zoom(.tele))
        try await mouse(.leftMouseDragged, x: 320, y: 105)
        XCTAssertNil(console.manual)
        try await mouse(.leftMouseDragged, x: 225, y: 127)
        XCTAssertNil(console.manual)
        try await mouse(.leftMouseUp, x: 225, y: 127)

        // Resizing the window into compact mode replaces the deck.
        try await mouse(.leftMouseDown)
        XCTAssertEqual(console.manual, .move(x: 1, y: 0))
        window.contentView = nil
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)
        await console.shutdown()
    }
}
