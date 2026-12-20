import CoreGraphics
import Foundation

/// Coordinates are in uncropped frame units. The same affine transform drives
/// both the simulated viewfinder pixels and the test ground truth.
public struct CameraPose: Equatable, Sendable {
    public var pan: Double
    public var tilt: Double
    public var zoom: Double

    public init(pan: Double = 0, tilt: Double = 0, zoom: Double = 1) {
        self.pan = pan
        self.tilt = tilt
        self.zoom = zoom
    }

    public func project(_ box: CGRect) -> CGRect {
        let x = 0.5 + (Double(box.minX) - 0.5 - pan) * zoom
        let y = 0.5 + (Double(box.minY) - 0.5 + tilt) * zoom
        return CGRect(x: x, y: y, width: Double(box.width) * zoom, height: Double(box.height) * zoom)
    }
}

@MainActor
public final class MockCameraController: CameraController {
    public private(set) var pose = CameraPose()
    public private(set) var velocity = Velocity.stopped
    public private(set) var focus = FocusMode.automatic
    public private(set) var zoomRate = 0.0
    public private(set) var lastCommand: CameraCommand?
    public private(set) var commandCount = 0
    private var presets: [Int: CameraPose] = [
        1: .init(), 2: .init(zoom: 1.28), 3: .init(pan: -0.22, zoom: 1.38),
        4: .init(pan: 0.22, zoom: 1.38), 5: .init(tilt: 0.08, zoom: 1.68),
        6: .init(pan: -0.12, zoom: 1.22), 7: .init(pan: 0.12, zoom: 1.22),
        8: .init(tilt: 0.09, zoom: 1.15), 9: .init(tilt: -0.05, zoom: 1.12),
    ]

    public init() {}

    public func send(_ command: CameraCommand) throws {
        if case .preset(_, let id) = command, !(0...254).contains(id) {
            throw CameraError.invalidPreset(limit: 254)
        }
        lastCommand = command
        commandCount += 1
        switch command {
        case .drive(let value): velocity = value
        case let .zoom(direction, speed):
            let rate = 0.08 * Double(1 + min(7, max(0, speed)))
            zoomRate = direction == .tele ? rate : (direction == .wide ? -rate : 0)
        case .focus(let mode):
            switch mode {
            case .automatic, .manual, .lock, .unlock:
                focus = mode
            case .onePush, .snap:
                break
            }
        case .preset(.set, let id): presets[id] = pose
        case .preset(.clear, let id): presets.removeValue(forKey: id)
        case .preset(.recall, let id):
            stopMotion()
            if let saved = presets[id] { pose = saved }
        case .home:
            stopMotion()
            pose = CameraPose()
        default: break
        }
    }

    public func advance(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        pose.pan = min(0.55, max(-0.55, pose.pan + Double(velocity.pan) * 0.040 * seconds / pose.zoom))
        pose.tilt = min(0.48, max(-0.48, pose.tilt + Double(velocity.tilt) * 0.045 * seconds / pose.zoom))
        pose.zoom = min(3.5, max(1, pose.zoom + zoomRate * seconds))
    }

    private func stopMotion() {
        velocity = .stopped
        zoomRate = 0
    }

    public func shutdown() async { stopMotion() }
}
