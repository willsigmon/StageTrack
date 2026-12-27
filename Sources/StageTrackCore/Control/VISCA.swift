import Foundation

@MainActor
public protocol CameraController: AnyObject {
    func send(_ command: CameraCommand) throws
    func shutdown() async
}

public enum VISCATransport: String, CaseIterable, Codable, Sendable {
    case udp, tcp
}

public enum PresetAction: UInt8, Sendable {
    case clear = 0, set = 1, recall = 2
}

public enum FocusMode: Sendable {
    case automatic, manual, onePush, snap, lock, unlock
}

public enum ZoomDirection: Sendable {
    case tele, wide, stop
}

public enum PositionInquiry: Sendable {
    case panTilt, zoom
}

/// Signed VISCA steps. Positive is right/up; zero stops that axis.
public struct Velocity: Equatable, Sendable {
    public let pan: Int
    public let tilt: Int
    public static let stopped = Velocity(pan: 0, tilt: 0)

    public init(pan: Int, tilt: Int) {
        self.pan = min(24, max(-24, pan))
        self.tilt = min(20, max(-20, tilt))
    }
}

public enum CameraCommand: Equatable, Sendable {
    case drive(Velocity)
    case zoom(ZoomDirection, speed: Int)
    case focus(FocusMode)
    case preset(PresetAction, Int)
    /// Preset recall speed. `1` is slow and `24` is fast (`0x01`…`0x18`).
    case presetSpeed(Int)
    /// PTZOptics G2 Motion Sync. When this is on, it overrides the web UI preset speed.
    case motionSync(Bool)
    /// Motion Sync max speed, same 1…24 stage as preset recall speed.
    case motionSyncSpeed(Int)
    case home
    case inquiry(PositionInquiry)

    public static let stop = Self.drive(.stopped)
    public static let stopZoom = Self.zoom(.stop, speed: 0)

    public var isInquiry: Bool {
        if case .inquiry = self { return true }
        return false
    }
}

public enum CameraError: Error, LocalizedError, Equatable, Sendable {
    case invalidPreset(limit: Int), reservedPreset(String), invalidAddress, malformedResponse, notReady
    case rejected(UInt8), http(Int), invalidStream, invalidCredentials

    public var errorDescription: String? {
        switch self {
        case .invalidPreset(let limit): return "Choose a preset between 0 and \(limit)."
        case .reservedPreset(let reason): return reason
        case .invalidAddress: return "Check the camera host, VISCA address (1–7) and port (1–65535)."
        case .malformedResponse: return "Unexpected camera reply. Check the model and protocol."
        case .notReady: return "Camera control is not connected. Check the port and reconnect."
        case .rejected(let code):
            return String(format: "Camera rejected a command (VISCA %02X). Check the model and VISCA address.", code)
        case .http(let code): return "Camera HTTP request failed (\(code)). Check CGI support and access."
        case .invalidStream: return "Enter an rtsp:// URL without credentials. Use the login fields for authentication."
        case .invalidCredentials: return "Enter the RTSP username for this password."
        }
    }
}

public enum VISCAResponse: Equatable, Sendable {
    case acknowledgement(socket: UInt8)
    case completion(socket: UInt8)
    case error(socket: UInt8, code: UInt8)
    case panTilt(pan: Int16, tilt: Int16)
    case zoom(UInt16)
}

/// The address byte is `0x80 | address` (address 1 is `0x81`). UDP framing and
/// the VISCA address are different layers; do not prepend an IP header to TCP.
public enum VISCA {
    public static func payload(_ command: CameraCommand, address: Int = 1, maxPreset: Int = 89) throws -> [UInt8] {
        guard (1...7).contains(address) else { throw CameraError.invalidAddress }
        let camera = UInt8(0x80 | address)
        let limit = min(254, max(0, maxPreset))
        switch command {
        case .drive(let velocity):
            let pan: UInt8 = velocity.pan == 0 ? 3 : (velocity.pan < 0 ? 1 : 2)
            let tilt: UInt8 = velocity.tilt == 0 ? 3 : (velocity.tilt > 0 ? 1 : 2)
            // Speeds are mandatory and nonzero even when direction is stop.
            return [camera, 0x01, 0x06, 0x01, UInt8(max(abs(velocity.pan), 1)),
                    UInt8(max(abs(velocity.tilt), 1)), pan, tilt, 0xFF]
        case let .zoom(direction, speed):
            let step = UInt8(min(7, max(0, speed)))
            let value: UInt8 = direction == .stop ? 0 : (direction == .tele ? 0x20 : 0x30) | step
            return [camera, 0x01, 0x04, 0x07, value, 0xFF]
        case .focus(let mode):
            switch mode {
            case .automatic: return [camera, 0x01, 0x04, 0x38, 0x02, 0xFF]
            case .manual: return [camera, 0x01, 0x04, 0x38, 0x03, 0xFF]
            case .onePush: return [camera, 0x01, 0x04, 0x18, 0x01, 0xFF]
            case .snap: return [camera, 0x01, 0x04, 0x38, 0x04, 0xFF]
            case .lock: return [camera, 0x0A, 0x04, 0x68, 0x02, 0xFF]
            case .unlock: return [camera, 0x0A, 0x04, 0x68, 0x03, 0xFF]
            }
        case .presetSpeed(let speed):
            return [camera, 0x01, 0x06, 0x01, speedByte(speed), 0xFF]
        case .motionSync(let enabled):
            return [camera, 0x0A, 0x11, 0x13, enabled ? 0x02 : 0x03, 0xFF]
        case .motionSyncSpeed(let speed):
            // `pq` in the G2 manual is one speed byte, 0x01…0x18.
            return [camera, 0x0A, 0x11, 0x14, speedByte(speed), 0xFF]
        case let .preset(action, index):
            guard (0...limit).contains(index) else { throw CameraError.invalidPreset(limit: limit) }
            return [camera, 0x01, 0x04, 0x3F, action.rawValue, UInt8(index), 0xFF]
        case .home: return [camera, 0x01, 0x06, 0x04, 0xFF]
        case .inquiry(.panTilt): return [camera, 0x09, 0x06, 0x12, 0xFF]
        case .inquiry(.zoom): return [camera, 0x09, 0x04, 0x47, 0xFF]
        }
    }

    /// PTZOptics documents preset and Motion Sync speeds as 1…24.
    static func speedByte(_ speed: Int) -> UInt8 {
        UInt8(min(24, max(1, speed)))
    }

    /// G2 reserves these numbers. 90 is Home, 95 opens the menu, 255 is stop.
    /// Recalling them from a tracking fallback or a wide slot is not a shot.
    public static func reservedPreset(_ id: Int, generation: CameraGeneration) -> String? {
        switch generation {
        case .pt12xSdiWhG2, .ptzOpticsG2:
            switch id {
            case 90:
                return "Preset 90 is Home on this PTZOptics camera. Choose another slot."
            case 91...94, 96...99:
                return "Preset \(id) is reserved on PTZOptics G2. Choose another slot."
            case 95:
                return "Preset 95 opens the camera menu on PTZOptics G2. Choose another slot."
            case 255:
                return "Preset 255 stops motion. It is not a stored shot."
            default:
                return nil
            }
        case .autoGeneric, .ptzOpticsG3Move:
            return nil
        }
    }

    /// Step off a reserved number in the direction the stepper moved.
    public static func nearestUsablePreset(_ id: Int, limit: Int, generation: CameraGeneration,
                                           towardHigher: Bool) -> Int {
        let cap = min(254, max(0, limit))
        let start = min(cap, max(0, id))
        if reservedPreset(start, generation: generation) == nil { return start }
        let direction = towardHigher ? 1 : -1
        func usable(_ value: Int) -> Bool {
            (0...cap).contains(value) && reservedPreset(value, generation: generation) == nil
        }
        for step in 1...32 where usable(start + direction * step) {
            return start + direction * step
        }
        for step in 1...32 where usable(start - direction * step) {
            return start - direction * step
        }
        return min(cap, 1)
    }

    public static func packet(_ command: CameraCommand, transport: VISCATransport,
                              sequence: UInt32 = 0, udpHeader: Bool = true,
                              address: Int = 1, maxPreset: Int = 89) throws -> Data {
        let bytes = try payload(command, address: address, maxPreset: maxPreset)
        guard transport == .udp, udpHeader else { return Data(bytes) }
        let header: [UInt8] = [
            0x01, command.isInquiry ? 0x10 : 0x00, 0x00, UInt8(bytes.count),
            UInt8(sequence >> 24), UInt8(truncatingIfNeeded: sequence >> 16),
            UInt8(truncatingIfNeeded: sequence >> 8), UInt8(truncatingIfNeeded: sequence),
        ]
        return Data(header + bytes)
    }

    public static func decode(_ packet: Data, hasHeader: Bool = false) throws
        -> (sequence: UInt32?, response: VISCAResponse) {
        let (sequence, bytes) = try envelope(packet, hasHeader: hasHeader)
        return (sequence, try reply(bytes))
    }

    private static func envelope(_ packet: Data, hasHeader: Bool) throws -> (UInt32?, [UInt8]) {
        let bytes = Array(packet)
        guard hasHeader else { return (nil, bytes) }
        guard bytes.count >= 11, bytes[0] == 1, bytes[1] == 0x11,
              Int(bytes[2]) * 256 + Int(bytes[3]) == bytes.count - 8 else {
            throw CameraError.malformedResponse
        }
        let sequence = bytes[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return (sequence, Array(bytes.dropFirst(8)))
    }

    private static func reply(_ bytes: [UInt8]) throws -> VISCAResponse {
        guard bytes.count >= 3, bytes[0] == 0x90, bytes.last == 0xFF else {
            throw CameraError.malformedResponse
        }
        let socket = bytes[1] & 0x0F
        switch (bytes[1] & 0xF0, bytes.count) {
        case (0x40, 3): return .acknowledgement(socket: socket)
        case (0x50, 3): return .completion(socket: socket)
        case (0x60, 4): return .error(socket: socket, code: bytes[2])
        case (0x50, 7), (0x50, 11):
            guard socket == 0, bytes[2..<(bytes.count - 1)].allSatisfy({ $0 < 16 }) else {
                throw CameraError.malformedResponse
            }
            func value(at offset: Int) -> UInt16 {
                bytes[offset..<(offset + 4)].reduce(UInt16(0)) { ($0 << 4) | UInt16($1) }
            }
            if bytes.count == 7 { return .zoom(value(at: 2)) }
            return .panTilt(pan: Int16(bitPattern: value(at: 2)), tilt: Int16(bitPattern: value(at: 6)))
        default: throw CameraError.malformedResponse
        }
    }

    /// Accept combined replies only if the entire datagram is valid. Never
    /// scan past a bad UDP header to find a spurious position or stop reply.
    /// TCP fragmentation is handled upstream by VISCAStreamDecoder.
    public static func responses(in packet: Data, hasHeader: Bool) -> [(sequence: UInt32?, response: VISCAResponse)] {
        guard let (sequence, bytes) = try? envelope(packet, hasHeader: hasHeader),
              bytes.last == 0xFF else { return [] }
        var result: [(UInt32?, VISCAResponse)] = []
        var start = 0
        for end in bytes.indices where bytes[end] == 0xFF {
            guard let response = try? reply(Array(bytes[start...end])) else { return [] }
            result.append((sequence, response))
            start = end + 1
        }
        return result
    }
}

/// TCP may fragment a reply or deliver multiple replies in the same read.
struct VISCAStreamDecoder {
    private var partial = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        var packets: [Data] = []
        for byte in chunk {
            if byte == 0x90 { partial.removeAll(keepingCapacity: true) }
            guard !partial.isEmpty || byte == 0x90 else { continue }
            partial.append(byte)
            if byte == 0xFF {
                packets.append(partial)
                partial = Data()
            } else if partial.count >= 16 {
                partial.removeAll(keepingCapacity: true)
            }
        }
        return packets
    }
}

/// Commands sent around a preset recall on a PTZOptics G2. Motion Sync, when
/// left on at the camera's fast cap, ignores the web UI preset-speed number.
/// The sync cap and the recall speed are therefore the same calm value.
public struct PresetTransition: Equatable, Sendable {
    public var speed: Int
    public var motionSync: Bool
    public var recall: Int

    public init(speed: Int, motionSync: Bool, recall: Int) {
        self.speed = speed
        self.motionSync = motionSync
        self.recall = recall
    }

    public func commands(for generation: CameraGeneration) -> [CameraCommand] {
        let speed = min(24, max(1, self.speed))
        var steps: [CameraCommand] = []
        if generation.usesG2PresetMotion {
            steps.append(.motionSyncSpeed(speed))
            steps.append(.motionSync(motionSync))
            steps.append(.presetSpeed(speed))
        }
        steps.append(.preset(.recall, recall))
        return steps
    }

    /// Unlock first. A preset saved in manual focus also locks focus on some G2 firmware.
    public static let autofocusRestore: [CameraCommand] = [.focus(.unlock), .focus(.automatic)]

    /// Wait this long after the recall packet before treating a completion as
    /// "the move finished", so a setup-command completion cannot fire autofocus early.
    public static let completionGrace: Duration = .milliseconds(400)
    /// If UDP drops the completion, still restore autofocus after the move should have ended.
    public static let fallbackDelay: Duration = .seconds(5)
    public static let simulatorFallback: Duration = .milliseconds(200)
    /// Gap between unlock and autofocus, and before the confirming autofocus pulse.
    public static let focusGap: Duration = .milliseconds(120)
    public static let confirmDelay: Duration = .milliseconds(700)
}

extension CameraCommand {
    /// Apply the profile's preset range and, when asked, reverse pan and tilt.
    /// Zoom, focus, home and presets keep their direction. The returned drive
    /// is what goes on the wire; the console still shows the operator's direction.
    public func prepared(for configuration: CameraConfiguration) throws -> CameraCommand {
        if case .preset(_, let id) = self {
            let limit = configuration.presetLimit
            guard (0...limit).contains(id) else { throw CameraError.invalidPreset(limit: limit) }
            if let reason = VISCA.reservedPreset(id, generation: configuration.generation) {
                throw CameraError.reservedPreset(reason)
            }
        }
        guard configuration.invertPanTilt, case .drive(let velocity) = self else { return self }
        return .drive(Velocity(pan: -velocity.pan, tilt: -velocity.tilt))
    }
}
