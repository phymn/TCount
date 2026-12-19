import Foundation
import Vision
import CoreML
import CoreVideo
import ImageIO
import CoreGraphics
#if canImport(TCountCore)
import TCountCore
#endif

/// Person / head observations from Vision (and optional Core ML). No face recognition, no gender.
final class PersonDetector: @unchecked Sendable {
    private let sequence = VNSequenceRequestHandler()
    private let coreMLModel: VNCoreMLModel?

    init() {
        self.coreMLModel = CoreMLRuntime.loadOptionalPersonModel()
    }

    var usesCustomCoreML: Bool { coreMLModel != nil }

    func detect(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .right) -> [Detection] {
        var detections: [Detection] = []
        let human = VNDetectHumanRectanglesRequest()
        human.upperBodyOnly = false

        var requests: [VNRequest] = [human]
        let coreMLRequest: VNCoreMLRequest?
        if let coreMLModel {
            let request = VNCoreMLRequest(model: coreMLModel)
            request.imageCropAndScaleOption = .scaleFill
            coreMLRequest = request
            requests.append(request)
        } else {
            coreMLRequest = nil
        }

        do {
            try sequence.perform(requests, on: pixelBuffer, orientation: orientation)
        } catch {
            return []
        }

        let width = Float(CVPixelBufferGetWidth(pixelBuffer))
        let height = Float(CVPixelBufferGetHeight(pixelBuffer))

        if let results = human.results {
            for obs in results where obs.confidence >= 0.25 {
                detections.append(Self.box(from: obs.boundingBox, score: obs.confidence, kind: .person, width: width, height: height))
            }
        }

        if let coreMLRequest, let results = coreMLRequest.results {
            detections.append(contentsOf: Self.decodeCoreML(results, width: width, height: height))
        }

        return DepthFusion.suppressDuplicates(detections.filter { $0.kind == .person }, iouThreshold: 0.55)
    }

    private static func box(
        from normalized: CGRect,
        score: Float,
        kind: DetectionKind,
        width: Float,
        height: Float
    ) -> Detection {
        // Vision boxes are origin bottom-left, normalized.
        let x = Float(normalized.origin.x) * width
        let y = (1 - Float(normalized.origin.y) - Float(normalized.height)) * height
        let w = Float(normalized.width) * width
        let h = Float(normalized.height) * height
        return Detection(box: Box(x: x, y: y, width: w, height: h), score: score, kind: kind)
    }

    private static func decodeCoreML(_ results: [VNObservation], width: Float, height: Float) -> [Detection] {
        var out: [Detection] = []
        for obs in results {
            if let recognized = obs as? VNRecognizedObjectObservation {
                let label = recognized.labels.first
                let name = label?.identifier.lowercased() ?? "person"
                guard name.contains("person") || name.contains("human") || name == "0" else { continue }
                let score = label?.confidence ?? recognized.confidence
                guard score >= 0.25 else { continue }
                out.append(box(from: recognized.boundingBox, score: score, kind: .person, width: width, height: height))
            }
        }
        return out
    }
}
