import Foundation
#if canImport(Network)
import Network
#else
import Glibc
#endif

public enum CameraGeneration: String, CaseIterable, Codable, Sendable {
    /// PTZOptics 12X-SDI Gen 2, white. Ron Ray Taylor's confirmed camera.
    case pt12xSdiWhG2
    case autoGeneric
    case ptzOpticsG2
    case ptzOpticsG3Move

    public var title: String {
        switch self {
        case .pt12xSdiWhG2: return "PT12X-SDI-WH-G2"
        case .autoGeneric: return "Generic VISCA"
        case .ptzOpticsG2: return "PTZOptics G2"
        case .ptzOpticsG3Move: return "PTZOptics G3 / Move"
        }
    }

    /// Preset recall speed and Motion Sync are G2 commands. Other profiles
    /// recall the preset without those packets.
    public var usesG2PresetMotion: Bool {
        switch self {
        case .pt12xSdiWhG2, .ptzOpticsG2: return true
        case .autoGeneric, .ptzOpticsG3Move: return false
        }
    }

    /// Commissioning starting points. The PT12X values match that camera's
    /// Gen 2 manual; they are not a measured motor curve.
    public var defaults: CameraProfile {
        switch self {
        case .pt12xSdiWhG2:
            return CameraProfile(
                speedExponent: 1.35,
                preferredTransport: .tcp,
                udpHeader: false,
                maxPreset: 254,
                brakeFraction: 0.84,
                recommendedTracking: .pt12xStageWalk,
                recommendedZone: .pt12xStage,
                opticsNote: "12× SDI Gen 2. TCP 5678 primary, UDP 1259 raw. Sub /2, main /1. Presets 0–254. Pan ±170°, tilt −30° to +90°."
            )
        case .autoGeneric:
            return CameraProfile(
                speedExponent: 1.0,
                opticsNote: "Starting point only. Match the port, header and stream path to the camera."
            )
        case .ptzOpticsG2:
            return CameraProfile(
                speedExponent: 1.20,
                opticsNote: "G2 starting point. Use PT12X-SDI-WH-G2 for that specific camera."
            )
        case .ptzOpticsG3Move:
            return CameraProfile(
                speedExponent: 1.10,
                onePush: .snap,
                opticsNote: "G3 / Move starting point, with snap focus."
            )
        }
    }
}

public struct CameraProfile: Equatable, Sendable {
    public var udpPort: Int
    public var tcpPort: Int
    public var rtspPort: Int
    public var mainPath: String
    public var subPath: String
    public var speedExponent: Double
    public var onePush: FocusMode
    public var preferredTransport: VISCATransport
    /// Sony 8-byte header on UDP. PT12X-SDI-WH-G2 UDP 1259 is raw VISCA.
    public var udpHeader: Bool
    /// Highest VISCA preset index. 254 is 255 presets (0–254).
    public var maxPreset: Int
    /// Stop a correction once the subject is back inside this fraction of the deadzone.
    public var brakeFraction: Double
    public var recommendedTracking: TrackingSettings
    public var recommendedZone: StageZone
    public var opticsNote: String

    public init(
        udpPort: Int = 1259,
        tcpPort: Int = 5678,
        rtspPort: Int = 554,
        mainPath: String = "/1",
        subPath: String = "/2",
        speedExponent: Double,
        onePush: FocusMode = .onePush,
        preferredTransport: VISCATransport = .udp,
        udpHeader: Bool = true,
        maxPreset: Int = 89,
        brakeFraction: Double = 0.72,
        recommendedTracking: TrackingSettings = TrackingSettings(),
        recommendedZone: StageZone = StageZone(),
        opticsNote: String = ""
    ) {
        self.udpPort = udpPort
        self.tcpPort = tcpPort
        self.rtspPort = rtspPort
        self.mainPath = mainPath
        self.subPath = subPath
        self.speedExponent = speedExponent
        self.onePush = onePush
        self.preferredTransport = preferredTransport
        self.udpHeader = udpHeader
        self.maxPreset = maxPreset
        self.brakeFraction = brakeFraction
        self.recommendedTracking = recommendedTracking
        self.recommendedZone = recommendedZone
        self.opticsNote = opticsNote
    }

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
    public var generation: CameraGeneration = .pt12xSdiWhG2
    public var host = ""
    public var transport: VISCATransport = .tcp
    public var port = 5678
    public var udpHeader = false
    public var httpPort = 80
    public var useCGIForPresets = false
    public var stream: StreamChoice = .sub
    public var customURL = ""
    public var rtspPort = 554
    /// VISCA address 1–7. A single PT12X on the LAN is address 1 (`0x81`).
    public var viscaAddress = 1
    /// Reverse outgoing pan and tilt. Does not flip the camera picture.
    public var invertPanTilt = false
    /// 1 slow … 24 fast. Fresh installs use a calm church-broadcast speed.
    public var presetSpeed = 7
    /// On for G2 so pan, tilt and zoom arrive together. The speed above is
    /// also written as the Motion Sync cap, which otherwise overrides this.
    public var motionSync = true
    /// Presets stored in manual focus turn autofocus off when recalled.
    public var keepAutofocus = true

    public init() {}

    public var presetLimit: Int { generation.defaults.maxPreset }

    public mutating func select(_ transport: VISCATransport) {
        self.transport = transport
        port = generation.defaults.port(for: transport)
    }

    /// Ports, transport and UDP framing that still match the previous profile
    /// take the new profile's defaults. A value the operator changed stays.
    public mutating func select(_ generation: CameraGeneration) {
        let previous = self.generation.defaults
        let next = generation.defaults
        let transportIsDefault = transport == previous.preferredTransport
        let portIsDefault = port == previous.port(for: transport)
        if transportIsDefault && portIsDefault {
            transport = next.preferredTransport
            port = next.port(for: next.preferredTransport)
        } else if portIsDefault {
            port = next.port(for: transport)
        }
        if rtspPort == previous.rtspPort {
            rtspPort = next.rtspPort
        }
        if udpHeader == previous.udpHeader {
            udpHeader = next.udpHeader
        }
        self.generation = generation
    }

    public static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253, !host.utf8.contains(0) else { return false }
        if validIPv4(host) { return true }
#if canImport(Network)
        if IPv6Address(host) != nil { return true }
#else
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 { return true }
#endif
        guard host.contains(where: { $0.isLetter }) else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
            label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    /// Four decimal octets only. Network.framework's parser also accepts
    /// shorthand and would turn a half-typed "192.168.1" into 192.168.0.1.
    private static func validIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { octet in
            (1...3).contains(octet.utf8.count) && octet.utf8.allSatisfy { (48...57).contains($0) } &&
            UInt8(octet) != nil
        }
    }

    /// Don't turn paste errors like "-80", "12a59" or "567890" into a
    /// different, valid endpoint. Zero represents an unfinished field.
    public static func parsePort(_ input: String) -> Int {
        guard (1...5).contains(input.utf8.count), input.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(input), (1...65535).contains(value) else { return 0 }
        return value
    }

    public var controlProblem: String? {
        guard Self.validHost(host) else { return "Enter a camera IP address or hostname without a port or path." }
        guard (1...65535).contains(port) else { return "Enter a VISCA port from 1 to 65535." }
        guard (1...65535).contains(httpPort) else { return "Enter an HTTP port from 1 to 65535." }
        guard (1...7).contains(viscaAddress) else { return "Choose a VISCA address from 1 to 7." }
        return nil
    }

    public func validateControl() throws {
        guard controlProblem == nil else { throw CameraError.invalidAddress }
    }

    public func matchesControl(_ other: Self) -> Bool {
        host.lowercased() == other.host.lowercased() && port == other.port && transport == other.transport &&
        generation == other.generation && viscaAddress == other.viscaAddress &&
        (transport != .udp || udpHeader == other.udpHeader)
    }

    public var streamHost: String? {
        stream == .custom ? URLComponents(string: customURL)?.host : host
    }

    /// Match the decoder's limit before replacing a working session, including
    /// any percent-encoded login. Use the same checks for a pasted URL on disk.
    static let streamByteLimit = 3072

    private var customStream: URLComponents? {
        let prefix = "rtsp://"
        guard customURL.utf8.count <= Self.streamByteLimit,
              customURL.prefix(prefix.count).lowercased() == prefix,
              customURL.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !customURL.utf8.contains(where: { $0 < 32 || $0 == 127 }),
              let parts = URLComponents(string: customURL), let host = parts.host,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let url = parts.url, url.absoluteString.utf8.count <= Self.streamByteLimit else { return nil }
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        guard Self.validHost(bare) else { return nil }
        // Foundation can report nil for both an absent port and an overflowing
        // one. Only an actually absent port may use RTSP's default.
        let authority = customURL.dropFirst(prefix.count).prefix { $0 != "/" && $0 != "?" }.lowercased()
        let endpoint = bare.contains(":") ? "[\(bare.lowercased())]" : bare.lowercased()
        if authority != endpoint {
            guard authority.hasPrefix(endpoint + ":"), let port = parts.port, port > 0,
                  Self.parsePort(String(authority.dropFirst(endpoint.count + 1))) == port else { return nil }
        }
        return parts
    }

    public func streamURL(login: StreamLogin = StreamLogin()) throws -> URL {
        var parts = URLComponents()
        if stream == .custom {
            guard let custom = customStream else { throw CameraError.invalidStream }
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
        guard let url = parts.url, url.absoluteString.utf8.count <= Self.streamByteLimit else {
            throw CameraError.invalidStream
        }
        return url
    }

    /// A pasted login or query token must not leak to the JSON file.
    public var persistable: Self {
        var safe = self
        if !Self.validHost(host) { safe.host = "" }
        safe.viscaAddress = min(7, max(1, viscaAddress))
        safe.presetSpeed = min(24, max(1, presetSpeed))
        if let url = customStream, url.query == nil { return safe }
        safe.customURL = ""
        return safe
    }

    private enum CodingKeys: String, CodingKey {
        case generation, host, transport, port, udpHeader, httpPort, useCGIForPresets
        case stream, customURL, rtspPort, viscaAddress, invertPanTilt
        case presetSpeed, motionSync, keepAutofocus
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let generation = try container.decodeIfPresent(CameraGeneration.self, forKey: .generation) ?? .pt12xSdiWhG2
        let profile = generation.defaults
        let transport = try container.decodeIfPresent(VISCATransport.self, forKey: .transport) ?? profile.preferredTransport
        self.generation = generation
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.transport = transport
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? profile.port(for: transport)
        udpHeader = try container.decodeIfPresent(Bool.self, forKey: .udpHeader) ?? profile.udpHeader
        httpPort = try container.decodeIfPresent(Int.self, forKey: .httpPort) ?? 80
        useCGIForPresets = try container.decodeIfPresent(Bool.self, forKey: .useCGIForPresets) ?? false
        stream = try container.decodeIfPresent(StreamChoice.self, forKey: .stream) ?? .sub
        customURL = try container.decodeIfPresent(String.self, forKey: .customURL) ?? ""
        rtspPort = try container.decodeIfPresent(Int.self, forKey: .rtspPort) ?? profile.rtspPort
        viscaAddress = try container.decodeIfPresent(Int.self, forKey: .viscaAddress) ?? 1
        invertPanTilt = try container.decodeIfPresent(Bool.self, forKey: .invertPanTilt) ?? false
        presetSpeed = min(24, max(1, try container.decodeIfPresent(Int.self, forKey: .presetSpeed) ?? 7))
        let g2Motion = generation == .pt12xSdiWhG2 || generation == .ptzOpticsG2
        motionSync = try container.decodeIfPresent(Bool.self, forKey: .motionSync) ?? g2Motion
        keepAutofocus = try container.decodeIfPresent(Bool.self, forKey: .keepAutofocus) ?? (generation == .pt12xSdiWhG2)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(generation, forKey: .generation)
        try container.encode(host, forKey: .host)
        try container.encode(transport, forKey: .transport)
        try container.encode(port, forKey: .port)
        try container.encode(udpHeader, forKey: .udpHeader)
        try container.encode(httpPort, forKey: .httpPort)
        try container.encode(useCGIForPresets, forKey: .useCGIForPresets)
        try container.encode(stream, forKey: .stream)
        try container.encode(customURL, forKey: .customURL)
        try container.encode(rtspPort, forKey: .rtspPort)
        try container.encode(viscaAddress, forKey: .viscaAddress)
        try container.encode(invertPanTilt, forKey: .invertPanTilt)
        try container.encode(presetSpeed, forKey: .presetSpeed)
        try container.encode(motionSync, forKey: .motionSync)
        try container.encode(keepAutofocus, forKey: .keepAutofocus)
    }
}
