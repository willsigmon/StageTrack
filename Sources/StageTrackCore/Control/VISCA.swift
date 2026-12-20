import Foundation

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
    case invalidPreset(limit: Int), invalidAddress, malformedResponse, notReady
    case rejected(UInt8), http(Int), invalidStream, invalidCredentials

    public var errorDescription: String? {
        switch self {
        case .invalidPreset(let limit): return "Choose a preset between 0 and \(limit)."
        case .invalidAddress: return "Check the camera host, VISCA address (1–7) and port (1–65535)."
        case .malformedResponse: return "Unexpected camera reply. Check the model and protocol."
        case .notReady: return "Camera control is not connected. Check the port and reconnect."
        case .rejected(let code): return String(format: "Camera rejected a command (VISCA %02X).", code)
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
        case let .preset(action, index):
            guard (0...limit).contains(index) else { throw CameraError.invalidPreset(limit: limit) }
            return [camera, 0x01, 0x04, 0x3F, action.rawValue, UInt8(index), 0xFF]
        case .home: return [camera, 0x01, 0x06, 0x04, 0xFF]
        case .inquiry(.panTilt): return [camera, 0x09, 0x06, 0x12, 0xFF]
        case .inquiry(.zoom): return [camera, 0x09, 0x04, 0x47, 0xFF]
        }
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
        var bytes = Array(packet)
        var sequence: UInt32?
        if hasHeader {
            guard bytes.count >= 11, bytes[0] == 1, bytes[1] == 0x11,
                  Int(bytes[2]) * 256 + Int(bytes[3]) == bytes.count - 8 else {
                throw CameraError.malformedResponse
            }
            sequence = bytes[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            bytes.removeFirst(8)
        }
        guard bytes.count >= 3, bytes[0] == 0x90, bytes.last == 0xFF else {
            throw CameraError.malformedResponse
        }
        let socket = bytes[1] & 0x0F
        switch (bytes[1] & 0xF0, bytes.count) {
        case (0x40, 3): return (sequence, .acknowledgement(socket: socket))
        case (0x50, 3): return (sequence, .completion(socket: socket))
        case (0x60, 4): return (sequence, .error(socket: socket, code: bytes[2]))
        case (0x50, 7), (0x50, 11):
            guard socket == 0, bytes[2..<(bytes.count - 1)].allSatisfy({ $0 < 16 }) else {
                throw CameraError.malformedResponse
            }
            func value(at offset: Int) -> UInt16 {
                bytes[offset..<(offset + 4)].reduce(UInt16(0)) { ($0 << 4) | UInt16($1) }
            }
            if bytes.count == 7 { return (sequence, .zoom(value(at: 2))) }
            return (sequence, .panTilt(pan: Int16(bitPattern: value(at: 2)),
                                      tilt: Int16(bitPattern: value(at: 6))))
        default: throw CameraError.malformedResponse
        }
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

extension CameraCommand {
    /// Apply the profile's preset range and, when asked, reverse pan and tilt.
    /// Zoom, focus, home and presets keep their direction. The returned drive
    /// is what goes on the wire; the console still shows the operator's direction.
    public func prepared(for configuration: CameraConfiguration) throws -> CameraCommand {
        if case .preset(_, let id) = self {
            let limit = configuration.presetLimit
            guard (0...limit).contains(id) else { throw CameraError.invalidPreset(limit: limit) }
        }
        guard configuration.invertPanTilt, case .drive(let velocity) = self else { return self }
        return .drive(Velocity(pan: -velocity.pan, tilt: -velocity.tilt))
    }
}
