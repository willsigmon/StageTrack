import Foundation
import Network

public enum CameraGeneration: String, CaseIterable, Codable, Sendable {
    case autoGeneric, ptzOpticsG2, ptzOpticsG3Move

    public var title: String {
        switch self {
        case .autoGeneric: return "Generic VISCA"
        case .ptzOpticsG2: return "PTZOptics G2"
        case .ptzOpticsG3Move: return "PTZOptics G3 / Move"
        }
    }

    /// Starting points for commissioning, not calibrated motor constants.
    public var defaults: CameraProfile {
        switch self {
        case .autoGeneric: return CameraProfile(speedExponent: 1.0)
        case .ptzOpticsG2: return CameraProfile(speedExponent: 1.20)
        case .ptzOpticsG3Move: return CameraProfile(speedExponent: 1.10, onePush: .snap)
        }
    }
}

public struct CameraProfile: Equatable, Sendable {
    public var udpPort = 1259
    public var tcpPort = 5678
    public var rtspPort = 554
    public var mainPath = "/1"
    public var subPath = "/2"
    public var speedExponent: Double
    public var onePush: FocusMode = .onePush

    public func port(for transport: VISCATransport) -> Int {
        transport == .udp ? udpPort : tcpPort
    }
}

public enum StreamChoice: String, CaseIterable, Codable, Sendable {
    case sub, main, custom
}

/// Kept out of the Codable configuration. Never include in status messages.
public struct StreamLogin: Equatable, Sendable {
    public var username: String
    public var password: String

    public init(username: String = "", password: String = "") {
        self.username = username
        self.password = password
    }
}

public struct CameraConfiguration: Equatable, Codable, Sendable {
    public var generation: CameraGeneration = .autoGeneric
    public var host = ""
    public var transport: VISCATransport = .udp
    public var port = CameraGeneration.autoGeneric.defaults.udpPort
    public var udpHeader = true
    public var httpPort = 80
    public var useCGIForPresets = false
    public var stream: StreamChoice = .sub
    public var customURL = ""
    public var rtspPort = CameraGeneration.autoGeneric.defaults.rtspPort

    public init() {}

    public mutating func select(_ transport: VISCATransport) {
        self.transport = transport
        port = generation.defaults.port(for: transport)
    }

    /// Keep a port the operator changed. Ports still equal to the previous
    /// profile's defaults take the new profile's defaults; custom values stay.
    public mutating func select(_ generation: CameraGeneration) {
        let previous = self.generation.defaults
        let next = generation.defaults
        if port == previous.port(for: transport) {
            port = next.port(for: transport)
        }
        if rtspPort == previous.rtspPort {
            rtspPort = next.rtspPort
        }
        self.generation = generation
    }

    public static func validHost(_ host: String) -> Bool {
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return true }
        guard !host.isEmpty, host.utf8.count <= 253, host.contains(where: { $0.isLetter }) else {
            return false
        }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
            label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    public func validateControl() throws {
        guard Self.validHost(host), (1...65535).contains(port), (1...65535).contains(httpPort) else {
            throw CameraError.invalidAddress
        }
    }

    public var streamHost: String? {
        stream == .custom ? URLComponents(string: customURL)?.host : host
    }

    public func streamURL(login: StreamLogin = StreamLogin()) throws -> URL {
        var parts = URLComponents()
        if stream == .custom {
            guard let custom = URLComponents(string: customURL),
                  custom.scheme?.lowercased() == "rtsp", let host = custom.host, !host.isEmpty,
                  custom.user == nil, custom.password == nil, custom.fragment == nil,
                  (1...65535).contains(custom.port ?? 554),
                  customURL.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                throw CameraError.invalidStream
            }
            parts = custom
        } else {
            guard Self.validHost(host), (1...65535).contains(rtspPort) else {
                throw CameraError.invalidAddress
            }
            parts.scheme = "rtsp"
            parts.host = host.contains(":") ? "[\(host)]" : host
            parts.port = rtspPort
            parts.path = stream == .sub ? generation.defaults.subPath : generation.defaults.mainPath
        }
        if !login.username.isEmpty {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            parts.percentEncodedUser = login.username.addingPercentEncoding(withAllowedCharacters: allowed)
            parts.percentEncodedPassword = login.password.addingPercentEncoding(withAllowedCharacters: allowed)
        } else if !login.password.isEmpty {
            throw CameraError.invalidCredentials
        }
        guard let url = parts.url else { throw CameraError.invalidStream }
        return url
    }

    /// A pasted login or query token must not leak to the JSON file.
    public var persistable: Self {
        var safe = self
        if !Self.validHost(host) { safe.host = "" }
        if let url = URLComponents(string: customURL), url.scheme?.lowercased() == "rtsp",
           url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
            return safe
        }
        safe.customURL = ""
        return safe
    }
}
