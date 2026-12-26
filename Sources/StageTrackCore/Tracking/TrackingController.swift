import Foundation

public enum TrackingPhase: Equatable, Sendable {
    case searching, following, holding, fallback, lockLost
}

public struct TrackingOutput: Equatable, Sendable {
    public let phase: TrackingPhase
    public let target: CGRect?
    public let command: CameraCommand?
    public let velocity: Velocity
}

/// A deterministic, clock-injected controller. No timers or network I/O:
/// the same code runs for Vision, the simulator, and the closed-loop tests.
public struct TrackingController {
    private var pan = AxisServo()
    private var tilt = AxisServo()
    private var gate = VelocityGate()
    private var previous: Person?
    private var lastSeenAt: Double?
    private var drift = (dx: 0.0, dy: 0.0)
    private var filtered: CGRect?
    private var lastTime: Double?
    private var lostSince: Double?
    private var settleUntil: Double?
    public private(set) var isLocked = false

    /// The actual match, not necessarily the first detection or the smoothed
    /// reticle. A held box is a last known location, not a current observation.
    public var observation: Person? { lostSince == nil ? previous : nil }

    public init() {}

    /// Lock the smallest eligible person under the pointer if boxes overlap.
    /// A miss is a no-op, not permission to silently change subjects.
    @discardableResult
    public mutating func lock(at point: CGPoint, people: [Person], zone: StageZone) -> Bool {
        guard zone.rect.contains(point),
              let choice = people.filter({ zone.includes($0) && $0.box.contains(point) })
                .min(by: { $0.box.width * $0.box.height < $1.box.width * $1.box.height }) else {
            return false
        }
        resetTarget()
        previous = choice
        filtered = choice.box
        isLocked = true
        return true
    }

    /// Use after an explicit stop has been sent (pause, manual override, source change).
    public mutating func reset() { self = TrackingController() }

    public mutating func releaseLock() {
        resetTarget()
        isLocked = false
    }

    public mutating func update(people: [Person], at time: Double, settings: TrackingSettings,
                                zone: StageZone, profile: CameraGeneration = .autoGeneric,
                                driving: Bool = true) -> TrackingOutput {
        let tuning = profile.defaults
        var s = settings.clamped(toPreset: tuning.maxPreset)
        if !driving { s.fallbackEnabled = false }
        let dt = min(0.15, max(1.0 / 240, time - (lastTime ?? time - 1.0 / 30)))
        lastTime = time

        if let until = settleUntil, time < until {
            return output(.fallback)
        }
        settleUntil = nil
        if isLocked && previous == nil { return output(.lockLost) }
        // A different person may enter the last known box after an occlusion.
        // Expire the old lock before considering the first returning frame.
        if let lostSince, time - lostSince >= s.lostHold {
            return lost(at: time, settings: s)
        }

        let candidates = people.filter(zone.includes)
        guard let chosen = select(candidates, aim: s.deadzone, at: time) else {
            return lost(at: time, settings: s)
        }

        let recovering = lostSince != nil
        lostSince = nil
        let anchorChanged = previous?.anchor != chosen.anchor && previous != nil
        remember(chosen, at: time)
        let alpha = 1 - pow(s.smoothing, dt * 30)
        // A face that disappears is replaced by the top of the body. Those
        // two boxes are both the head, but a raw swap still ticks the servo.
        // Glide across the change; same-source frames keep the normal filter.
        let gentle = anchorChanged && !recovering
        let blend = gentle ? min(alpha, 1 - exp(-dt / 0.22)) : (recovering ? 1 : alpha)
        let box = smooth(chosen.box, alpha: blend)
        filtered = box
        guard driving else { return output(.following, target: box) }
        let x = pan.step(error: box.midX - s.deadzone.midX, radius: s.deadzoneX / 2, dt: dt,
                         limit: s.maxPan, sensitivity: s.sensitivity, exponent: tuning.speedExponent,
                         brakeFraction: tuning.brakeFraction)
        let y = tilt.step(error: s.verticalAim(forTarget: box) - box.midY, radius: s.deadzoneY / 2, dt: dt,
                          limit: s.maxTilt, sensitivity: s.sensitivity, exponent: tuning.speedExponent,
                          brakeFraction: tuning.brakeFraction)
        let command = gate.offer(Velocity(pan: x, tilt: y), at: time, rate: s.commandHz)
        return output(.following, target: box, command: command)
    }

    private mutating func remember(_ person: Person, at time: Double) {
        if let previous, let lastSeenAt, (0.004...0.25).contains(time - lastSeenAt) {
            let dt = time - lastSeenAt
            let alpha = 1 - exp(-dt / 0.075)
            let dx = (person.center.x - previous.center.x) / dt
            let dy = (person.center.y - previous.center.y) / dt
            let scale = max(1, hypot(dx, dy)) // Cap image drift at one frame width/sec.
            drift.dx += (dx / scale - drift.dx) * alpha
            drift.dy += (dy / scale - drift.dy) * alpha
        } else {
            drift = (0, 0)
        }
        previous = person
        lastSeenAt = time
    }

    private func select(_ people: [Person], aim: CGRect, at time: Double) -> Person? {
        if let previous {
            // A short, bounded prediction ranks nearby boxes during a crossing.
            // Never use predictions to steer the camera: no observation means
            // hold the shot. Long occlusions invalidate the motion estimate.
            let age = max(0, time - (lastSeenAt ?? time))
            let horizon = age > 0.25 ? 0 : min(0.15, age)
            let expected = CGPoint(x: previous.center.x + drift.dx * horizon,
                                   y: previous.center.y + drift.dy * horizon)
            let radius = min(0.18, max(0.075, previous.box.width * 0.95))
            let ranked = people.compactMap { person -> (person: Person, cost: Double)? in
                let distance = hypot(person.center.x - previous.center.x, person.center.y - previous.center.y)
                let ratio = Double(person.box.height / previous.box.height)
                guard distance <= radius, (0.5...2.0).contains(ratio) else { return nil }
                let error = hypot(person.center.x - expected.x, person.center.y - expected.y)
                return (person, error + 0.08 * abs(log(ratio)))
            }.sorted { $0.cost < $1.cost }
            guard let best = ranked.first else { return nil }
            // Near ties are ambiguous, not permission to pick by array order.
            if ranked.count > 1 && ranked[1].cost - best.cost < 0.012 { return nil }
            return best.person
        }
        func score(_ p: Person) -> Double {
            let distance = hypot(p.box.midX - aim.midX, p.box.midY - aim.midY)
            return p.confidence * 0.2 + p.box.height * 0.45 - distance
        }
        return people.max(by: { score($0) < score($1) })
    }

    private mutating func lost(at time: Double, settings s: TrackingSettings) -> TrackingOutput {
        // Hold the *shot*, never the last nonzero velocity. Repeat the offer
        // until the rate gate accepts a stop even at very high video FPS.
        let stop = gate.offer(.stopped, at: time, rate: s.commandHz)
        guard previous != nil else { return output(.searching, command: stop) }
        if lostSince == nil {
            pan = AxisServo()
            tilt = AxisServo()
            lostSince = time
        }
        guard time - (lostSince ?? time) >= s.lostHold, stop == nil, gate.last == .stopped else {
            return output(.holding, target: filtered, command: stop)
        }
        resetTarget()
        if s.fallbackEnabled {
            settleUntil = time + 1.2
            return output(.fallback, command: .preset(.recall, s.fallbackPreset))
        }
        return output(isLocked ? .lockLost : .searching)
    }

    private func smooth(_ box: CGRect, alpha: Double) -> CGRect {
        guard let old = filtered else { return box }
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * alpha }
        return CGRect(x: mix(old.minX, box.minX), y: mix(old.minY, box.minY),
                      width: mix(old.width, box.width), height: mix(old.height, box.height))
    }

    private mutating func resetTarget() {
        previous = nil
        lastSeenAt = nil
        drift = (0, 0)
        filtered = nil
        lastTime = nil
        lostSince = nil
        settleUntil = nil
        pan = AxisServo()
        tilt = AxisServo()
    }

    private func output(_ phase: TrackingPhase, target: CGRect? = nil,
                        command: CameraCommand? = nil) -> TrackingOutput {
        TrackingOutput(phase: phase, target: target, command: command, velocity: gate.last)
    }
}
