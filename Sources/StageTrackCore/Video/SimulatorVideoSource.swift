import CoreGraphics
import CoreVideo
import Foundation

/// A deterministic, camera-free stage. The plate is rendered once, not every
/// frame. Ground truth is projected through exactly the same pan/tilt/zoom as
/// the pixels, so manual control and closed-loop tracking work without Vision
/// having to recognize a drawing.
public actor SimulatorVideoSource {
    private var plate: CGImage?
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    public init() {}

    public func preview(at time: Double, pose: CameraPose, framing: FramingMode) throws -> PreviewFrame {
        let (frame, people) = try render(at: time, pose: pose, framing: framing)
        return PreviewFrame(image: try frame.image(), people: people, receivedAt: frame.receivedAt)
    }

    public func preview(at time: Double, pose: CameraPose, upperBodyOnly: Bool) throws -> PreviewFrame {
        try preview(at: time, pose: pose, framing: upperBodyOnly ? .upperBody : .fullBody)
    }

    public func render(at time: Double, pose: CameraPose, upperBodyOnly: Bool) throws -> (VideoFrame, [Person]) {
        try render(at: time, pose: pose, framing: upperBodyOnly ? .upperBody : .fullBody)
    }

    public func render(at time: Double, pose: CameraPose, framing: FramingMode) throws -> (VideoFrame, [Person]) {
        let stage = try backdrop()
        let x = 480 + 222 * sin(time * 0.36 + 0.85)
        let right = cos(time * 0.36 + 0.85) >= 0
        let stride = sin(time * 5.7) * abs(cos(time * 0.36 + 0.85))
        let y = 431 - 4 * abs(stride)
        let frame = try VideoFrame { data, bytesPerRow in
            guard let c = CGContext(data: data, width: VideoFrame.width, height: VideoFrame.height,
                                    bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace,
                                    bitmapInfo: bitmap) else { throw VideoError.pixelBuffer }
            // Core Graphics draws in bottom-left coordinates; raw BGRA and
            // the tracking geometry use top-left, like the RTSP preview.
            c.translateBy(x: 0, y: CGFloat(VideoFrame.height))
            c.scaleBy(x: 1, y: -1)
            let dx = 480 - (480 + pose.pan * 960) * pose.zoom
            let dy = 270 - (270 - pose.tilt * 540) * pose.zoom
            c.translateBy(x: dx, y: dy)
            c.scaleBy(x: pose.zoom, y: pose.zoom)
            c.draw(stage, in: CGRect(x: -576, y: -300, width: 2112, height: 1140))
            c.translateBy(x: x, y: y)
            c.scaleBy(x: right ? 1 : -1, y: 1)
            StageDrawing(c).speaker(stride: stride, time: time)
        }

        // Include the outstretched hand and stride without a centroid jump
        // when the speaker changes direction. Head mode uses the drawn head,
        // which sits on top of that body box, so rehearsal matches live framing.
        let subject: CGRect
        let anchor: HeadAnchor
        switch framing {
        case .head:
            subject = CGRect(x: (x - 26) / 960, y: (y - 266) / 540, width: 52 / 960.0, height: 58 / 540.0)
            anchor = .face
        case .upperBody:
            subject = CGRect(x: (x - 64) / 960, y: (y - 265) / 540, width: 128 / 960.0, height: 153 / 540.0)
            anchor = .body
        case .fullBody:
            subject = CGRect(x: (x - 64) / 960, y: (y - 265) / 540, width: 128 / 960.0, height: 269 / 540.0)
            anchor = .body
        }
        let visible = pose.project(subject).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let tallEnough = framing == .head ? visible.height > 0.03 : visible.height > 0.08
        let people = visible.width > 0.02 && tallEnough ? [Person(box: visible, anchor: anchor)] : []
        return (frame, people)
    }

    private func backdrop() throws -> CGImage {
        if let plate { return plate }
        guard let c = CGContext(data: nil, width: 2112, height: 1140, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: bitmap) else { throw VideoError.pixelBuffer }
        c.translateBy(x: 576, y: 300)
        StageDrawing(c).backdrop()
        guard let image = c.makeImage() else { throw VideoError.preview }
        plate = image
        return image
    }
}
