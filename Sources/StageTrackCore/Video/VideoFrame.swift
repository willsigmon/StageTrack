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
        case .missingFFmpeg: return "FFmpeg not found. Install FFmpeg, then reconnect or use the simulator."
        case .decoderLaunch: return "FFmpeg could not start. Check the executable and reconnect."
        case .pixelBuffer: return "Could not allocate a video frame."
        case .endOfStream: return "Video interrupted. Check the RTSP URL, login and network."
        case .preview: return "Could not prepare the preview."
        case .vision: return "Person detection failed. Tracking paused."
        case .authentication: return "RTSP authentication failed. Check the username and password."
        case .streamNotFound: return "RTSP stream not found. Check the path (for example /1 or /2)."
        case .unreachable: return "Camera unreachable. Check the host, RTSP port and network."
        case .unsupportedCodec: return "Unsupported video codec. Try the other stream or update FFmpeg."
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
