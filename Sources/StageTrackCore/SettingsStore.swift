import Foundation

public struct OverlayOptions: Codable, Equatable, Sendable {
    public var people = true
    public var target = true
    public var deadzone = true
    public var zone = true
    public var telemetry = true
    public init() {}
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var camera: CameraConfiguration
    public var tracking: TrackingSettings
    public var zone: StageZone
    public var overlays: OverlayOptions
    public var presetLabels: [String]

    public init() {
        let profile = CameraGeneration.pt12xSdiWhG2.defaults
        camera = CameraConfiguration()
        tracking = profile.recommendedTracking
        zone = profile.recommendedZone
        overlays = OverlayOptions()
        presetLabels = ["Wide", "Center", "Left", "Right", "Close", "Left mid", "Right mid", "High", "Low"]
    }

    public var validated: Self {
        var result = self
        result.camera = camera.persistable
        result.tracking = tracking.clamped(toPreset: result.camera.generation.defaults.maxPreset)
        result.zone = zone.sanitized
        result.presetLabels = (0..<9).map { i in
            let name = presetLabels.indices.contains(i) ?
                presetLabels[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return name.isEmpty ? "Preset \(i + 1)" : String(name.prefix(24))
        }
        return result
    }
}

public struct SettingsStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

#if os(macOS)
    public static var standard: Self {
        SettingsStore(url: URL.applicationSupportDirectory
            .appending(path: "StageTrack/settings.json"))
    }
#endif

    public func load() throws -> AppSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppSettings() }
        return try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: url)).validated
    }

    public func save(_ value: AppSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value.validated)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
