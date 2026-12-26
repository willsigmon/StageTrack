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

    public static func presetLabel(_ text: String, slot: Int) -> String {
        // A label is one line, including after a paste or settings import.
        // Preserve composed characters (including joined emoji).
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(trimmed.prefix(24).map { $0.isNewline || $0 == "\t" ? " " : $0 })
        return name.isEmpty ? "Preset \(slot)" : name
    }

    public var validated: Self {
        var result = self
        result.camera = camera.persistable
        result.tracking = tracking.validated(for: result.camera.generation)
        result.zone = zone.sanitized
        result.presetLabels = (0..<9).map { i in
            Self.presetLabel(presetLabels.indices.contains(i) ? presetLabels[i] : "", slot: i + 1)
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
