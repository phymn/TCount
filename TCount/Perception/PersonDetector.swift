import Foundation
import Vision
import CoreML
import CoreVideo
import ImageIO
import CoreGraphics
#if canImport(TCountCore)
import TCountCore
#endif

/// Person observations from Vision rectangles, body pose, and optional Core ML.
/// No face recognition and no gender estimation.
final class PersonDetector: @unchecked Sendable {
    private let sequence = VNSequenceRequestHandler()
    private let coreMLModel: VNCoreMLModel?
    private var frameIndex = 0

    init() {
        self.coreMLModel = CoreMLRuntime.loadOptionalPersonModel()
    }

    var usesCustomCoreML: Bool { coreMLModel != nil }

    func detect(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .right) -> [Detection] {
        var detections: [Detection] = []

        let fullBody = VNDetectHumanRectanglesRequest()
        fullBody.upperBodyOnly = false
        let upperBody = VNDetectHumanRectanglesRequest()
        upperBody.upperBodyOnly = true
        let pose = VNDetectHumanBodyPoseRequest()
        frameIndex += 1

        var requests: [VNRequest] = [fullBody, upperBody]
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
        let mapped = ImageOrientation(rawValue: orientation.rawValue) ?? .right

        if let results = fullBody.results {
            for obs in results where obs.confidence >= 0.25 {
                var det = Self.box(from: obs.boundingBox, score: obs.confidence, orientation: mapped, width: width, height: height)
                det.source = .fullBody
                detections.append(det)
            }
        }
        if let results = upperBody.results {
            for obs in results where obs.confidence >= 0.25 {
                var det = Self.box(from: obs.boundingBox, score: obs.confidence * 0.98, orientation: mapped, width: width, height: height)
                det.source = .upperBody
                detections.append(det)
            }
        }
        let rectangles = detections
        let needsPose = rectangles.isEmpty || frameIndex % 2 == 0
        if needsPose {
            do {
                try sequence.perform([pose], on: pixelBuffer, orientation: orientation)
            } catch {
                // Rectangle detections still count if pose fails on this frame.
            }
            if let results = pose.results {
                for obs in results {
                    if let posed = Self.boxFromPose(obs, orientation: mapped, width: width, height: height) {
                        let overlapsRectangle = rectangles.contains {
                            DepthFusion.samePerson($0, posed)
                        }
                        if overlapsRectangle || posed.score >= 0.25 {
                            detections.append(posed)
                        }
                    }
                }
            }
        }
        if let coreMLRequest, let results = coreMLRequest.results {
            detections.append(contentsOf: Self.decodeCoreML(results, orientation: mapped, width: width, height: height))
        }

        return DepthFusion.mergeOverlappingPeople(detections.filter { $0.kind == .person })
    }

    private static func box(
        from normalized: CGRect,
        score: Float,
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> Detection {
        let mapped = VisionCoordinateMap.bufferBox(
            visionX: Float(normalized.origin.x),
            visionY: Float(normalized.origin.y),
            visionWidth: Float(normalized.width),
            visionHeight: Float(normalized.height),
            orientation: orientation,
            bufferWidth: width,
            bufferHeight: height
        )
        return Detection(box: mapped, score: score, kind: .person)
    }

    /// Tight box from body joints. Works for reclining, seated, and partly hidden people.
    private static func boxFromPose(
        _ observation: VNHumanBodyPoseObservation,
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> Detection? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        let confident = points.values.filter { $0.confidence >= 0.25 }
        guard confident.count >= 4 else { return nil }

        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX: Float = 0
        var maxY: Float = 0
        var scoreSum: Float = 0
        for point in confident {
            let x = Float(point.location.x)
            let y = Float(point.location.y)
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
            scoreSum += point.confidence
        }
        let padX = max(0.02, (maxX - minX) * 0.12)
        let padY = max(0.02, (maxY - minY) * 0.12)
        let vx = max(0, minX - padX)
        let vy = max(0, minY - padY)
        let vw = min(1, maxX + padX) - vx
        let vh = min(1, maxY + padY) - vy
        guard vw > 0.02, vh > 0.02 else { return nil }
        let score = min(0.95, scoreSum / Float(confident.count))
        var det = box(
            from: CGRect(x: CGFloat(vx), y: CGFloat(vy), width: CGFloat(vw), height: CGFloat(vh)),
            score: score,
            orientation: orientation,
            width: width,
            height: height
        )
        det.source = .pose
        return det
    }

    private static func decodeCoreML(
        _ results: [VNObservation],
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> [Detection] {
        var out: [Detection] = []
        for obs in results {
            if let recognized = obs as? VNRecognizedObjectObservation {
                let label = recognized.labels.first
                let name = label?.identifier.lowercased() ?? "person"
                guard name.contains("person") || name.contains("human") || name == "0" else { continue }
                let score = label?.confidence ?? recognized.confidence
                guard score >= 0.25 else { continue }
                var det = box(from: recognized.boundingBox, score: score, orientation: orientation, width: width, height: height)
                det.source = .coreML
                out.append(det)
            }
        }
        return out
    }
}
