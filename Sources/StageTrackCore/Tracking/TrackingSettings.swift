import CoreGraphics
import Foundation

/// All boxes, click points, offsets and masks use the displayed image's
/// normalized coordinates, with (0,0) at the top left (not Vision's origin).
public struct Person: Equatable, Sendable {
    public var box: CGRect
    public var confidence: Double

    public init(box: CGRect, confidence: Double = 1) {
        self.box = box
        self.confidence = confidence
    }

    public init(visionBox: CGRect, confidence: Double) {
        self.init(box: CGRect(x: visionBox.minX, y: 1 - visionBox.maxY,
                              width: visionBox.width, height: visionBox.height), confidence: confidence)
    }

    public var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
}

public struct StageZone: Codable, Equatable, Sendable {
    public var left: Double
    public var right: Double
    public var top: Double
    public var bottom: Double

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

    public func includes(_ person: Person) -> Bool {
        let box = person.box
        guard person.confidence >= 0.45, box.width > 0, box.height > 0,
              box.width <= 1, box.height <= 1, rect.contains(person.center) else { return false }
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
    /// Positive puts the target above the middle of the image.
    public var headroom = 0.06
    public var lostHold = 2.5
    public var fallbackEnabled = false
    public var fallbackPreset = 1
    public var upperBodyOnly = true
    public var commandHz = 18.0
    public init() {}

    /// Designate the wide-shot slot without enabling it. Fallback stays off
    /// until the operator confirms the real preset is safe and turns it on.
    public mutating func useAsWideFallback(_ id: Int) {
        fallbackPreset = min(89, max(0, id))
    }

    public var validated: Self {
        var s = self
        s.deadzoneX = min(0.6, max(0.01, deadzoneX))
        s.deadzoneY = min(0.6, max(0.01, deadzoneY))
        s.sensitivity = min(2.5, max(0.1, sensitivity))
        s.smoothing = min(0.97, max(0, smoothing))
        s.maxPan = min(24, max(1, maxPan))
        s.maxTilt = min(20, max(1, maxTilt))
        s.headroom = min(s.headroomLimit, max(-s.headroomLimit, headroom))
        s.lostHold = min(10, max(0.5, lostHold))
        s.fallbackPreset = min(89, max(0, fallbackPreset))
        s.commandHz = min(20, max(1, commandHz))
        return s
    }

    /// Even at maximum band height the whole guide must fit in the image.
    public var headroomLimit: Double { min(0.25, max(0, (1 - deadzoneY) / 2)) }

    public var deadzone: CGRect {
        CGRect(x: 0.5 - deadzoneX / 2, y: 0.5 - headroom - deadzoneY / 2,
               width: deadzoneX, height: deadzoneY)
    }
}
