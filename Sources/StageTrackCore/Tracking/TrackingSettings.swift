import Foundation

/// All boxes, click points, offsets and masks use the displayed image's
/// normalized coordinates, with (0,0) at the top left (not Vision's origin).
/// Where a tracked box came from. Face and body-head are both head-sized;
/// the controller blends across a change so a turned-away pastor does not pop.
public enum HeadAnchor: String, Codable, Sendable {
    case face, body
}

public struct Person: Equatable, Sendable {
    public var box: CGRect
    public var confidence: Double
    public var anchor: HeadAnchor

    public init(box: CGRect, confidence: Double = 1, anchor: HeadAnchor = .body) {
        self.box = box
        self.confidence = confidence
        self.anchor = anchor
    }

    public init(visionBox: CGRect, confidence: Double, anchor: HeadAnchor = .body) {
        self.init(box: CGRect(x: visionBox.minX, y: 1 - visionBox.maxY,
                              width: visionBox.width, height: visionBox.height),
                  confidence: confidence, anchor: anchor)
    }

    public var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    /// Validate before intersection or face/body matching. A rejected face
    /// must not consume a usable body, and malformed geometry must not steer.
    var isUsableDetection: Bool {
        (0.45...1).contains(confidence) &&
        box.origin.x.isFinite && box.origin.y.isFinite &&
        box.size.width > 0 && box.size.width <= 1 &&
        box.size.height > 0 && box.size.height <= 1 &&
        box.maxX > 0 && box.minX < 1 && box.maxY > 0 && box.minY < 1
    }
}

/// What the detector reports. Head is face-first, with the top of the body
/// as a fallback when the face is hidden.
public enum FramingMode: String, Codable, CaseIterable, Sendable {
    case head, upperBody, fullBody

    public var title: String {
        switch self {
        case .head: return "Head"
        case .upperBody: return "Upper body"
        case .fullBody: return "Full body"
        }
    }

    /// Body model used underneath head fallback. Full body is the only mode
    /// that asks Vision for the whole figure.
    public var detectsUpperBody: Bool {
        switch self {
        case .head, .upperBody: return true
        case .fullBody: return false
        }
    }
}

public struct StageZone: Codable, Equatable, Sendable {
    public var left: Double
    public var right: Double
    public var top: Double
    public var bottom: Double

    /// Keeps a typical sanctuary front row and side aisles outside a 12× wide shot.
    public static let pt12xStage = StageZone(left: 0.12, right: 0.88, top: 0.06, bottom: 0.76)

    public init(left: Double = 0.075, right: Double = 0.925, top: Double = 0.1, bottom: Double = 0.88) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }

    public var rect: CGRect {
        let x = min(0.95, max(0, left))
        let y = min(0.95, max(0, top))
        return CGRect(x: x, y: y, width: min(1, max(x + 0.05, right)) - x,
                      height: min(1, max(y + 0.05, bottom)) - y)
    }

    public init(rect: CGRect) {
        self.init(left: rect.minX, right: rect.maxX, top: rect.minY, bottom: rect.maxY)
    }

    /// Clamp each stored edge. A zone that is already inside the image is
    /// returned unchanged, so `0.88` does not become `0.88 - left + left`.
    public var sanitized: Self {
        let x = min(0.95, max(0, left))
        let y = min(0.95, max(0, top))
        return StageZone(
            left: x,
            right: min(1, max(x + 0.05, right)),
            top: y,
            bottom: min(1, max(y + 0.05, bottom))
        )
    }

    public func includes(_ person: Person) -> Bool {
        let box = person.box
        guard person.isUsableDetection, rect.contains(person.center) else { return false }
        // Disallow foreground passers whose centers just graze the boundary.
        let overlap = rect.intersection(box)
        return overlap.width * overlap.height >= box.width * box.height * 0.60
    }

    public func translated(dx: Double, dy: Double) -> Self {
        let x = min(1 - rect.maxX, max(-rect.minX, dx))
        let y = min(1 - rect.maxY, max(-rect.minY, dy))
        return StageZone(rect: rect.offsetBy(dx: x, dy: y))
    }
}

public struct TrackingSettings: Codable, Equatable, Sendable {
    /// Full width and height of the no-motion box, as fractions of the image.
    public var deadzoneX = 0.14
    public var deadzoneY = 0.12
    public var sensitivity = 1.0
    /// Fraction of the old measurement retained at 30 Hz. Zero disables filtering.
    public var smoothing = 0.76
    public var maxPan = 12
    public var maxTilt = 8
    /// Positive lifts the framing target. With head tracking this is air above
    /// the head, not a shove of the chest toward the top edge.
    public var headroom = 0.06
    public var lostHold = 2.5
    public var fallbackEnabled = false
    public var fallbackPreset = 1
    public var framing: FramingMode = .head
    public var commandHz = 18.0
    public init() {}

    /// Fresh-install tuning for a pastor walking under the PT12X's 12× lens.
    /// A wider deadzone and slower cap ignore sway; they are not a measured curve.
    public static let pt12xStageWalk: TrackingSettings = {
        var settings = TrackingSettings()
        settings.deadzoneX = 0.22
        settings.deadzoneY = 0.16
        settings.sensitivity = 0.70
        settings.smoothing = 0.88
        settings.maxPan = 6
        settings.maxTilt = 4
        settings.headroom = 0.08
        settings.lostHold = 3.5
        settings.fallbackEnabled = false
        settings.fallbackPreset = 1
        settings.framing = .head
        settings.commandHz = 12
        return settings
    }()

    /// Designate the wide-shot slot without enabling it. Fallback stays off
    /// until the operator confirms the real preset is safe and turns it on.
    /// The default cap is the generic/G2/G3 range. Pass the profile limit for a PT12X.
    public mutating func useAsWideFallback(_ id: Int, limit: Int = 89) {
        let cap = min(254, max(0, limit))
        fallbackPreset = min(cap, max(0, id))
    }

    /// Clamp to the VISCA byte range. Profile-specific caps use `maxPreset`.
    public var validated: Self { clamped(toPreset: 254) }

    /// A repaired display value is not authorization to recall that slot.
    public func validated(for generation: CameraGeneration) -> Self {
        let limit = generation.defaults.maxPreset
        var checked = clamped(toPreset: limit)
        if checked.fallbackPreset != fallbackPreset ||
            VISCA.reservedPreset(fallbackPreset, generation: generation) != nil {
            checked.fallbackPreset = VISCA.nearestUsablePreset(fallbackPreset, limit: limit,
                                                               generation: generation, towardHigher: false)
            checked.fallbackEnabled = false
        }
        return checked
    }

    public func clamped(toPreset maxPreset: Int) -> Self {
        var s = self
        s.deadzoneX = min(0.6, max(0.01, deadzoneX))
        s.deadzoneY = min(0.6, max(0.01, deadzoneY))
        s.sensitivity = min(2.5, max(0.1, sensitivity))
        s.smoothing = min(0.97, max(0, smoothing))
        s.maxPan = min(24, max(1, maxPan))
        s.maxTilt = min(20, max(1, maxTilt))
        s.headroom = min(s.headroomLimit, max(-s.headroomLimit, headroom))
        s.lostHold = min(10, max(0.5, lostHold))
        s.fallbackPreset = min(min(254, max(0, maxPreset)), max(0, fallbackPreset))
        s.commandHz = min(20, max(1, commandHz))
        return s
    }

    /// Even at maximum band height the whole guide must fit in the image.
    public var headroomLimit: Double { min(0.25, max(0, (1 - deadzoneY) / 2)) }

    /// Minimum image above the top of the framing box. Headroom may lift the
    /// head, but it may not park the top of the head above this line.
    public static let topClearance = 0.045

    public var deadzone: CGRect {
        CGRect(x: 0.5 - deadzoneX / 2, y: 0.5 - headroom - deadzoneY / 2,
               width: deadzoneX, height: deadzoneY)
    }

    /// Vertical aim for the center of `box`. Starts at the deadzone center,
    /// then drops only as far as needed so the top of the box stays on screen.
    public func verticalAim(forTarget box: CGRect) -> Double {
        let desired = deadzone.midY
        let clearance = Self.topClearance
        let minCenter = clearance + box.height / 2
        let maxCenter = 1 - clearance - box.height / 2
        guard minCenter <= maxCenter else {
            return min(1 - clearance, max(clearance, desired))
        }
        return min(maxCenter, max(minCenter, desired))
    }

    private enum CodingKeys: String, CodingKey {
        case deadzoneX, deadzoneY, sensitivity, smoothing, maxPan, maxTilt
        case headroom, lostHold, fallbackEnabled, fallbackPreset, framing, commandHz
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let base = TrackingSettings()
        deadzoneX = try container.decodeIfPresent(Double.self, forKey: .deadzoneX) ?? base.deadzoneX
        deadzoneY = try container.decodeIfPresent(Double.self, forKey: .deadzoneY) ?? base.deadzoneY
        sensitivity = try container.decodeIfPresent(Double.self, forKey: .sensitivity) ?? base.sensitivity
        smoothing = try container.decodeIfPresent(Double.self, forKey: .smoothing) ?? base.smoothing
        maxPan = try container.decodeIfPresent(Int.self, forKey: .maxPan) ?? base.maxPan
        maxTilt = try container.decodeIfPresent(Int.self, forKey: .maxTilt) ?? base.maxTilt
        headroom = try container.decodeIfPresent(Double.self, forKey: .headroom) ?? base.headroom
        lostHold = try container.decodeIfPresent(Double.self, forKey: .lostHold) ?? base.lostHold
        fallbackEnabled = try container.decodeIfPresent(Bool.self, forKey: .fallbackEnabled) ?? base.fallbackEnabled
        fallbackPreset = try container.decodeIfPresent(Int.self, forKey: .fallbackPreset) ?? base.fallbackPreset
        // 0.2 saved `upperBodyOnly` and aimed at the chest. A file without
        // `framing` migrates to the head, which is the 0.3 fix.
        framing = try container.decodeIfPresent(FramingMode.self, forKey: .framing) ?? .head
        commandHz = try container.decodeIfPresent(Double.self, forKey: .commandHz) ?? base.commandHz
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deadzoneX, forKey: .deadzoneX)
        try container.encode(deadzoneY, forKey: .deadzoneY)
        try container.encode(sensitivity, forKey: .sensitivity)
        try container.encode(smoothing, forKey: .smoothing)
        try container.encode(maxPan, forKey: .maxPan)
        try container.encode(maxTilt, forKey: .maxTilt)
        try container.encode(headroom, forKey: .headroom)
        try container.encode(lostHold, forKey: .lostHold)
        try container.encode(fallbackEnabled, forKey: .fallbackEnabled)
        try container.encode(fallbackPreset, forKey: .fallbackPreset)
        try container.encode(framing, forKey: .framing)
        try container.encode(commandHz, forKey: .commandHz)
    }
}
