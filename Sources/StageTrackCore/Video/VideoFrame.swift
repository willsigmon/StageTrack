import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import VideoToolbox

public enum VideoError: LocalizedError, Equatable {
    case missingFFmpeg, decoderLaunch, pixelBuffer, endOfStream, preview, vision
    /// Credential-free commissioning results. Messages never include a URL or login.
    case authentication, streamNotFound, unreachable, unsupportedCodec

    public var errorDescription: String? {
        switch self {
        case .missingFFmpeg:
            return "FFmpeg not found. Open Terminal and run: brew install ffmpeg. Then reconnect. The simulator needs no FFmpeg. Tracking stays paused."
        case .decoderLaunch:
            return "FFmpeg could not start. Open Terminal and run: brew reinstall ffmpeg. Then reconnect. Tracking stays paused."
        case .pixelBuffer: return "Could not allocate a video frame."
        case .endOfStream:
            return "Video interrupted. Tracking stays paused and will not resume on its own."
        case .preview: return "Could not prepare the preview."
        case .vision: return "Person detection failed. Tracking stays paused."
        case .authentication:
            return "RTSP login failed. Check the username and password, or leave them empty if RTSP Authorization is off. Tracking stays paused."
        case .streamNotFound:
            return "RTSP stream not found. Use Sub /2 for tracking or Main /1. Tracking stays paused."
        case .unreachable:
            return "Camera unreachable. Check the IP, that this Mac is on the camera LAN, and that RTSP port 554 is open. Tracking stays paused."
        case .unsupportedCodec:
            return "This FFmpeg build cannot decode the stream. Try Sub /2, or reinstall FFmpeg with H.264 support. Tracking stays paused."
        }
    }
}

/// Each buffer has one writer during construction. Once published, the pipe,
/// renderer, Vision and VideoToolbox only read it. Never reuse a live buffer.
public struct VideoFrame: @unchecked Sendable {
    public static let width = 960
    public static let height = 540
    public let pixelBuffer: CVPixelBuffer
    /// Local frame availability, not the camera's (unavailable) sensor time.
    public let receivedAt: TimeInterval

    init(width: Int = Self.width, height: Int = Self.height,
         fill: (UnsafeMutableRawPointer, Int) throws -> Void) throws {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw VideoError.pixelBuffer
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw VideoError.pixelBuffer }
        try fill(address, CVPixelBufferGetBytesPerRow(buffer))
        pixelBuffer = buffer
        receivedAt = ProcessInfo.processInfo.systemUptime
    }

    /// A pipe read is not necessarily one frame, and CoreVideo may pad each
    /// row. A partial last frame is discarded, never shown or fed to Vision.
    static func read(from fd: Int32, width: Int = Self.width, height: Int = Self.height) throws -> VideoFrame {
        try VideoFrame(width: width, height: height) { destination, stride in
            let packed = width * 4
            let rows = stride == packed ? 1 : height
            let length = rows == 1 ? packed * height : packed
            for row in 0..<rows {
                var offset = 0
                while offset < length {
                    let n = Darwin.read(fd, destination.advanced(by: row * stride + offset), length - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw VideoError.endOfStream }
                    offset += n
                }
            }
        }
    }

    public func image() throws -> CGImage {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image) == noErr,
              let image else { throw VideoError.preview }
        return image
    }
}

public struct PreviewFrame: Sendable {
    public let image: CGImage
    public let people: [Person]
    public let receivedAt: TimeInterval

    public init(image: CGImage, people: [Person], receivedAt: TimeInterval) {
        self.image = image
        self.people = people
        self.receivedAt = receivedAt
    }
}
