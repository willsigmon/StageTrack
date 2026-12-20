import CoreML
import Foundation
import Vision

/// One analysis at a time, off the main actor. The input stream drops old
/// frames rather than letting inference queue up stale movement decisions.
public actor HumanDetector {
    private var bodies: VNDetectHumanRectanglesRequest?
    private var faces: VNDetectFaceRectanglesRequest?
    private var bodyWasUpper = true
    public private(set) var selectedNeuralEngine = false

    public init() {}

    public func analyze(_ frame: VideoFrame, framing: FramingMode) throws -> PreviewFrame {
        switch framing {
        case .head:
            let facePeople = (try? detectFaces(in: frame)) ?? []
            let bodyPeople: [Person]
            do {
                bodyPeople = try detectBodies(in: frame, upperBodyOnly: true)
            } catch {
                guard !facePeople.isEmpty else { throw error }
                bodyPeople = []
            }
            let people = HeadFraming.assemble(faces: facePeople, bodies: bodyPeople, upperBody: true)
            return PreviewFrame(image: try frame.image(), people: people, receivedAt: frame.receivedAt)
        case .upperBody:
            let people = try detectBodies(in: frame, upperBodyOnly: true)
            return PreviewFrame(image: try frame.image(), people: people, receivedAt: frame.receivedAt)
        case .fullBody:
            let people = try detectBodies(in: frame, upperBodyOnly: false)
            return PreviewFrame(image: try frame.image(), people: people, receivedAt: frame.receivedAt)
        }
    }

    /// Body-only entry used by tests that still pass the 0.2 flag.
    public func analyze(_ frame: VideoFrame, upperBodyOnly: Bool) throws -> PreviewFrame {
        try analyze(frame, framing: upperBodyOnly ? .upperBody : .fullBody)
    }

    private func detectBodies(in frame: VideoFrame, upperBodyOnly: Bool) throws -> [Person] {
        let detection: VNDetectHumanRectanglesRequest
        if let bodies, bodyWasUpper == upperBodyOnly {
            detection = bodies
        } else {
            detection = VNDetectHumanRectanglesRequest()
            detection.upperBodyOnly = upperBodyOnly
            installEngine(on: detection)
            bodies = detection
            bodyWasUpper = upperBodyOnly
        }
        try perform(detection, on: frame)
        return (detection.results ?? []).map {
            Person(visionBox: $0.boundingBox, confidence: Double($0.confidence), anchor: .body)
        }
    }

    private func detectFaces(in frame: VideoFrame) throws -> [Person] {
        let detection: VNDetectFaceRectanglesRequest
        if let faces {
            detection = faces
        } else {
            detection = VNDetectFaceRectanglesRequest()
            installEngine(on: detection)
            faces = detection
        }
        try perform(detection, on: frame)
        return (detection.results ?? []).map {
            Person(visionBox: $0.boundingBox, confidence: Double($0.confidence), anchor: .face)
        }
    }

    private func installEngine(on request: VNRequest) {
        selectedNeuralEngine = false
        if let devices = try? request.supportedComputeStageDevices[.main],
           let engine = devices.first(where: { if case .neuralEngine = $0 { return true }; return false }) {
            request.setComputeDevice(engine, for: .main)
            selectedNeuralEngine = true
        }
    }

    private func perform(_ request: VNRequest, on frame: VideoFrame) throws {
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.pixelBuffer, orientation: .up)
        do {
            try handler.perform([request])
        } catch where selectedNeuralEngine {
            // Some OS/model combinations advertise ANE but cannot execute
            // that revision. Let Vision choose the fallback for this session.
            selectedNeuralEngine = false
            request.setComputeDevice(nil, for: .main)
            try handler.perform([request])
        }
    }
}
