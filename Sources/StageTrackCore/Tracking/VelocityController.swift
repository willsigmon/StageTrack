import Foundation

/// One damped PD servo per axis. Brake inside the smaller band and don't
/// re-arm until the target leaves the outer edge. A derivative spike may
/// slow a move down but cannot reverse it across the subject.
struct AxisServo {
    private var running = false
    private var lastError: Double?
    private var derivative = 0.0
    private var speed = 0.0

    mutating func step(error: Double, radius: Double, dt: Double, limit: Int,
                       sensitivity: Double, exponent: Double, brakeFraction: Double = 0.72) -> Int {
        let slope = (error - (lastError ?? error)) / dt
        derivative += (slope - derivative) * (1 - exp(-dt / 0.12))
        lastError = error
        let brake = min(0.95, max(0.5, brakeFraction))
        running = abs(error) > radius * (running ? brake : 1.0)

        let sign = error < 0 ? -1.0 : 1.0
        let proportional = abs(error) - radius * 0.65
        let damping = min(0.10, max(-0.10, 0.105 * derivative * sign))
        let effort = min(1.0, max(0, (proportional + damping) * 2.6 * sensitivity))
        let magnitude = max(1, pow(effort, exponent) * Double(limit))
        var desired = running ? sign * magnitude : 0
        if speed * desired < 0 { desired = 0 }
        let maxDelta = (abs(desired) < abs(speed) ? 50.0 : 32.0) * dt
        speed += min(maxDelta, max(-maxDelta, desired - speed))
        speed = min(Double(limit), max(-Double(limit), speed))
        return Int(speed.rounded())
    }
}

struct VelocityGate {
    private(set) var last = Velocity.stopped
    private var lastTime = -Double.infinity

    mutating func offer(_ velocity: Velocity, at time: Double, rate: Double) -> CameraCommand? {
        guard last != velocity, time - lastTime + 1e-9 >= 1 / rate else { return nil }
        last = velocity
        lastTime = time
        return .drive(velocity)
    }
}
