import CoreML
import Foundation
import Vision

/// One request at a time, off the main actor. The input stream drops old
/// frames rather than letting inference queue up stale movement decisions.
public actor HumanDetector {
    private var request: VNDetectHumanRectanglesRequest?
    public private(set) var selectedNeuralEngine = false

    public init() {}

    public func analyze(_ frame: VideoFrame, upperBodyOnly: Bool) throws -> PreviewFrame {
        let detection: VNDetectHumanRectanglesRequest
        if let request, request.upperBodyOnly == upperBodyOnly {
            detection = request
        } else {
            detection = VNDetectHumanRectanglesRequest()
            detection.upperBodyOnly = upperBodyOnly
            selectedNeuralEngine = false
            if let devices = try? detection.supportedComputeStageDevices[.main],
               let engine = devices.first(where: { if case .neuralEngine = $0 { return true }; return false }) {
                detection.setComputeDevice(engine, for: .main)
                selectedNeuralEngine = true
            }
            request = detection
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.pixelBuffer, orientation: .up)
        do {
            try handler.perform([detection])
        } catch where selectedNeuralEngine {
            // Some OS/model combinations advertise ANE but cannot execute
            // that revision. Let Vision choose the fallback for this session.
            selectedNeuralEngine = false
            detection.setComputeDevice(nil, for: .main)
            try handler.perform([detection])
        }
        let people = (detection.results ?? []).map {
            Person(visionBox: $0.boundingBox, confidence: Double($0.confidence))
        }
        return PreviewFrame(image: try frame.image(), people: people, receivedAt: frame.receivedAt)
    }
}
