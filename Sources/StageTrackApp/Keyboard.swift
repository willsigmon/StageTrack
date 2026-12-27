import AppKit
import StageTrackCore

/// Local events only. Never intercept ProPresenter shortcuts, text entry,
/// modified shortcuts, menus or sheets. Ignore auto-repeat: VISCA moves until
/// the corresponding stop, not one step per repeated keyDown.
@MainActor
final class Keyboard {
    private let console: OperatorConsole
    private var monitor: Any?
    private var held: [UInt16: Jog] = [:]
    private var lastJog: Jog?
    private var owner: UInt?

    init(console: OperatorConsole) { self.console = console }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown, .leftMouseDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self else { return false }
                if event.type == .leftMouseDown {
                    self.releaseKeys()
                    return false
                }
                let window = NSApp.keyWindow
                let protected = window == nil || window?.sheetParent != nil || window?.attachedSheet != nil ||
                    Self.controlOwnsKey(event.keyCode, responder: window?.firstResponder)
                return self.handle(event, protected: protected)
            }
            return handled ? nil : event
        }
    }

    /// Full Keyboard Access uses Space to press the focused control and the
    /// arrows to navigate it. Those keystrokes must not start a camera move.
    static func controlOwnsKey(_ code: UInt16, responder: NSResponder?) -> Bool {
        if responder is NSText || responder is NSTextField { return true }
        return responder is NSControl && (code == 49 || (123...126).contains(code))
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        releaseKeys()
    }

    func releaseKeys() {
        held.removeAll()
        if let lastJog, owner == console.motionGeneration { console.endManual(lastJog) }
        lastJog = nil
        owner = nil
    }

    func handle(_ event: NSEvent, protected: Bool) -> Bool {
        if owner != console.motionGeneration { releaseKeys() }
        let code = event.keyCode
        if event.type == .keyUp {
            guard held.removeValue(forKey: code) != nil else { return false }
            updateMotion()
            return true
        }
        let modifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        guard !protected, event.modifierFlags.intersection(modifiers).isEmpty else { return false }
        if code == 49 || code == 53 {
            if !event.isARepeat {
                releaseKeys()
                if code == 49 { console.toggleTracking() }
                else { console.emergencyStop() }
            }
            return true
        }
        guard let jog = direction(code, characters: event.charactersIgnoringModifiers?.lowercased()) else { return false }
        guard console.canJog else { return false }
        if !event.isARepeat, held[code] == nil {
            held[code] = jog
            updateMotion()
        }
        return true
    }

    private func direction(_ key: UInt16, characters: String?) -> Jog? {
        switch key {
        case 123: return .move(x: -1, y: 0)
        case 124: return .move(x: 1, y: 0)
        case 125: return .move(x: 0, y: -1)
        case 126: return .move(x: 0, y: 1)
        default: break
        }
        switch characters {
        case "w": return .move(x: 0, y: 1)
        case "a": return .move(x: -1, y: 0)
        case "s": return .move(x: 0, y: -1)
        case "d": return .move(x: 1, y: 0)
        case "+", "=": return .zoom(.tele)
        case "-": return .zoom(.wide)
        default: return nil
        }
    }

    private func updateMotion() {
        var x = 0
        var y = 0
        var zoom = 0
        for key in held.values {
            switch key {
            case let .move(dx, dy): x += dx; y += dy
            case .zoom(let direction): zoom += direction == .tele ? 1 : -1
            }
        }
        let next: Jog?
        if zoom != 0 { next = .zoom(zoom > 0 ? .tele : .wide) }
        else if x != 0 || y != 0 { next = .move(x: x.signum(), y: y.signum()) }
        else { next = nil }
        if let next { console.beginManual(next) }
        else if let lastJog { console.endManual(lastJog) }
        lastJog = next
        owner = console.motionGeneration
    }
}
