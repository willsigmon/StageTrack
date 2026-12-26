import Foundation
import StageTrackCore

/// A working video feed is independent of a confirmed control channel.
enum ControlState: Equatable {
    case simulator, connecting, checking, ready, reconnecting, unavailable(String), rejected(UInt8)

    var label: String {
        switch self {
        case .simulator: return "Simulated controls"
        case .connecting: return "Connecting VISCA"
        case .checking: return "Checking VISCA"
        case .ready: return "VISCA responding"
        case .reconnecting: return "Reconnecting VISCA"
        case .unavailable: return "No VISCA reply"
        case .rejected: return "Inquiry rejected"
        }
    }

    var message: String {
        if case .unavailable(let reason) = self { return reason }
        if case .rejected(let code) = self { return CameraError.rejected(code).localizedDescription }
        return label
    }

    var needsAttention: Bool {
        switch self {
        case .reconnecting, .unavailable, .rejected: return true
        default: return false
        }
    }
}

extension OperatorConsole {
    /// Speak changes that need attention, not every frame, speed, or retry.
    var announcement: String? {
        if let warning { return warning }
        if phase == .lockLost { return "Lock lost. Tracking paused. Release the lock or choose a person again." }
        switch source {
        case .failed(let reason): return "No video. \(reason)"
        case .interrupted: return "Video interrupted. Tracking paused."
        default: break
        }
        return control.needsAttention ? "\(control.label). Open Camera to check the connection." : nil
    }

    var connectionProblem: String? {
        if let problem = draft.controlProblem { return problem }
        if draft.stream != .custom && !(1...65535).contains(draft.rtspPort) {
            return "Enter an RTSP port from 1 to 65535."
        }
        do {
            _ = try draft.streamURL(login: login)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var startBlocker: String? {
        if editingZone { return "Finish editing the stage zone first." }
        if switching { return "Wait for the source change to finish." }
        if sendingCGI { return "Wait for the camera request to finish." }
        if phase == .lockLost || (locked && phase == .fallback) {
            return "Release the lock or select a person, then start tracking."
        }
        if phase == .holding { return "Wait for the person to return or release the lock." }
        if !canControl { return "Open Camera and read position to check VISCA." }
        if !hasFreshFrame { return "Wait for a fresh video frame." }
        return nil
    }

    var startHelp: String {
        if tracking { return "Pause tracking and release the lock (Space)." }
        if let startBlocker { return startBlocker }
        return locked ? "Follow the locked person (Space)." : "Follow a person in the zone automatically (Space)."
    }

    var trackingStatus: String {
        if manual != nil { return "Manual override" }
        if editingZone { return "Editing zone" }
        if phase == .lockLost { return "Lock lost" }
        if phase == .fallback { return "Wide fallback" }
        if !tracking { return locked ? "Paused · Locked" : "Tracking paused" }
        switch phase {
        case .following: return locked ? "Following lock" : "Auto tracking"
        case .holding: return "Holding shot"
        default: return "Searching zone"
        }
    }

    var trackingDetail: String {
        if editingZone { return "Tracking paused" }
        if !simulator && !controlReady { return control.label }
        if frame == nil { return source == .simulator ? "Preparing stage" : source.label }
        if manual != nil { return "Tracking paused" }
        if let preparingPreset { return "Preparing preset \(preparingPreset)" }
        if sendingCGI { return "Request pending" }
        switch phase {
        case .holding: return "Last known position"
        case .lockLost: return "Release or relock"
        case .fallback: return "Preset \(settings.tracking.fallbackPreset) requested"
        case .following:
            if simulator { return "Simulated " + settings.tracking.framing.title.lowercased() }
            if settings.tracking.framing != .head { return settings.tracking.framing.title }
            return targetAnchor == .face ? "Face detected" : "Head estimated"
        case .searching:
            let count = people.count
            if count == 0 { return "No one in zone" }
            return count == 1 ? "1 person in zone" : "\(count) people in zone"
        }
    }
}
