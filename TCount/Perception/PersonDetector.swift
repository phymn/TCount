import Foundation
import Vision
import CoreML
import CoreVideo
import ImageIO
import CoreGraphics
#if canImport(TCountCore)
import TCountCore
#endif

/// Person observations from the bundled Core ML detector, with Apple Vision fallback.
/// No face recognition and no gender estimation.
final class PersonDetector: @unchecked Sendable {
    private let sequence = VNSequenceRequestHandler()
    private var coreMLModel: VNCoreMLModel?
    private var rawModel: MLModel?
    private var visionRequest: VNCoreMLRequest?
    private var backend: ComputeBackend = .neuralEngine
    private var frameIndex = 0
    private(set) var lastInferenceFailed = false

    init() {
        reload(backend: .neuralEngine)
    }

    var usesCustomCoreML: Bool { coreMLModel != nil || rawModel != nil }
    var computeBackend: ComputeBackend { backend }

    func reload(backend: ComputeBackend) {
        self.backend = backend
        rawModel = CoreMLRuntime.loadPersonModel(backend: backend)
        if let rawModel {
            coreMLModel = try? VNCoreMLModel(for: rawModel)
        } else {
            coreMLModel = nil
        }
        if let coreMLModel {
            let request = VNCoreMLRequest(model: coreMLModel)
            request.imageCropAndScaleOption = .scaleFit
            visionRequest = request
        } else {
            visionRequest = nil
        }
    }

    func detect(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .right) -> [Detection] {
        lastInferenceFailed = false
        if usesCustomCoreML {
            let core = detectWithCoreML(pixelBuffer: pixelBuffer, orientation: orientation)
            if !lastInferenceFailed {
                return core
            }
        }
        return detectWithAppleVision(pixelBuffer: pixelBuffer, orientation: orientation)
    }

    private func detectWithCoreML(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> [Detection] {
        let width = Float(CVPixelBufferGetWidth(pixelBuffer))
        let height = Float(CVPixelBufferGetHeight(pixelBuffer))
        let mapped = ImageOrientation(rawValue: orientation.rawValue) ?? .right

        if let visionRequest {
            do {
                try sequence.perform([visionRequest], on: pixelBuffer, orientation: orientation)
            } catch {
                return predictRaw(pixelBuffer: pixelBuffer, orientation: mapped, width: width, height: height)
            }
            // A successful request with zero people is a valid empty frame.
            // Do not run the model again or fall through to Apple Vision.
            let results = visionRequest.results ?? []
            if results.contains(where: { $0 is VNRecognizedObjectObservation }) {
                let decoded = Self.decodeCoreML(results, orientation: mapped, width: width, height: height)
                return DepthFusion.mergeOverlappingPeople(decoded)
            }
            if results.contains(where: { $0 is VNCoreMLFeatureValueObservation }) {
                let decoded = Self.decodeFeatureObservations(results, orientation: mapped, width: width, height: height)
                return DepthFusion.mergeOverlappingPeople(decoded)
            }
            return []
        }

        return predictRaw(pixelBuffer: pixelBuffer, orientation: mapped, width: width, height: height)
    }

    private func predictRaw(
        pixelBuffer: CVPixelBuffer,
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> [Detection] {
        guard let rawModel else {
            lastInferenceFailed = true
            return []
        }
        do {
            let input = MLFeatureProviderFromBuffer(pixelBuffer)
            let output = try rawModel.prediction(from: input)
            let decoded = Self.decodeFeatureProvider(output, orientation: orientation, width: width, height: height)
            return DepthFusion.mergeOverlappingPeople(decoded)
        } catch {
            lastInferenceFailed = true
            return []
        }
    }

    private func detectWithAppleVision(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> [Detection] {
        var detections: [Detection] = []

        let fullBody = VNDetectHumanRectanglesRequest()
        fullBody.upperBodyOnly = false
        let upperBody = VNDetectHumanRectanglesRequest()
        upperBody.upperBodyOnly = true
        let pose = VNDetectHumanBodyPoseRequest()
        frameIndex += 1

        let requests: [VNRequest] = [fullBody, upperBody]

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
                guard score >= 0.14 else { continue }
                var det = box(from: recognized.boundingBox, score: score, orientation: orientation, width: width, height: height)
                det.source = .coreML
                out.append(det)
            }
        }
        return out
    }

    private static func decodeFeatureObservations(
        _ results: [VNObservation],
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> [Detection] {
        var arrays: [(name: String, values: [Float], shape: [Int])] = []
        for obs in results {
            guard let feature = obs as? VNCoreMLFeatureValueObservation,
                  let multi = feature.featureValue.multiArrayValue else { continue }
            arrays.append((feature.featureName, floats(from: multi), shape(of: multi)))
        }
        return detections(from: arrays, orientation: orientation, width: width, height: height)
    }

    private static func decodeFeatureProvider(
        _ provider: MLFeatureProvider,
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> [Detection] {
        var arrays: [(name: String, values: [Float], shape: [Int])] = []
        for name in provider.featureNames {
            guard let multi = provider.featureValue(for: name)?.multiArrayValue else { continue }
            arrays.append((name, floats(from: multi), shape(of: multi)))
        }
        return detections(from: arrays, orientation: orientation, width: width, height: height)
    }

    private static func detections(
        from arrays: [(name: String, values: [Float], shape: [Int])],
        orientation: ImageOrientation,
        width: Float,
        height: Float
    ) -> [Detection] {
        let coordinates = arrays.first { $0.name.lowercased().contains("coord") }
        let confidence = arrays.first { $0.name.lowercased().contains("conf") }
        let raw: [YOLORawBox]
        if let coordinates, let confidence {
            raw = YOLOPersonDecoder.decodeCoordinatesConfidence(
                coordinates: coordinates.values,
                coordinateShape: coordinates.shape,
                confidence: confidence.values,
                confidenceShape: confidence.shape,
                imageWidth: 640,
                imageHeight: 640,
                confidenceThreshold: 0.14
            )
        } else if let primary = arrays.max(by: { $0.values.count < $1.values.count }) {
            raw = YOLOPersonDecoder.decode(
                values: primary.values,
                shape: primary.shape,
                imageWidth: 640,
                imageHeight: 640,
                confidence: 0.14
            )
        } else {
            return []
        }
        let oriented = VisionCoordinateMap.orientedSize(
            bufferWidth: width,
            bufferHeight: height,
            orientation: orientation
        )
        return raw.map { item in
            // Feature tensors are normalized to the square model canvas after `.scaleFit`.
            let modelX = item.x / 640
            let modelY = item.y / 640
            let modelW = item.width / 640
            let modelH = item.height / 640
            let fitted = LetterboxMap.unmap(
                modelX: modelX,
                modelY: modelY,
                modelWidth: modelW,
                modelHeight: modelH,
                orientedWidth: oriented.width,
                orientedHeight: oriented.height
            )
            let nx = fitted.x
            let ny = 1 - fitted.y - fitted.height
            var det = box(
                from: CGRect(
                    x: CGFloat(nx),
                    y: CGFloat(ny),
                    width: CGFloat(fitted.width),
                    height: CGFloat(fitted.height)
                ),
                score: item.score,
                orientation: orientation,
                width: width,
                height: height
            )
            det.source = .coreML
            return det
        }
    }

    private static func floats(from array: MLMultiArray) -> [Float] {
        let count = array.count
        guard count > 0 else { return [] }
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        switch array.dataType {
        case .float32:
            let base = array.dataPointer.assumingMemoryBound(to: Float.self)
            return StridedFloatCopy.copyFloat32(count: count, shape: shape, strides: strides, base: base)
        case .float16:
            return copyConverted(count: count, shape: shape, strides: strides, base: array.dataPointer.assumingMemoryBound(to: Float16.self)) { Float($0) }
        case .double:
            return copyConverted(count: count, shape: shape, strides: strides, base: array.dataPointer.assumingMemoryBound(to: Double.self)) { Float($0) }
        default:
            return copyConverted(count: count, shape: shape, strides: strides, base: array.dataPointer.assumingMemoryBound(to: Float.self)) { $0 }
        }
    }

    private static func copyConverted<T>(
        count: Int,
        shape: [Int],
        strides: [Int],
        base: UnsafePointer<T>,
        convert: (T) -> Float
    ) -> [Float] {
        var out = Array(repeating: Float(0), count: count)
        if StridedFloatCopy.isContiguous(shape: shape, strides: strides) {
            for i in 0..<count { out[i] = convert(base[i]) }
        } else {
            for i in 0..<count {
                out[i] = convert(base[StridedFloatCopy.storageOffset(linear: i, shape: shape, strides: strides)])
            }
        }
        return out
    }

    private static func shape(of array: MLMultiArray) -> [Int] {
        array.shape.map { $0.intValue }
    }
}

/// Minimal feature provider so a raw Core ML model can run on a pixel buffer.
/// A class is required because `MLFeatureProvider` is an Objective-C protocol.
private final class MLFeatureProviderFromBuffer: MLFeatureProvider {
    let pixelBuffer: CVPixelBuffer
    init(_ pixelBuffer: CVPixelBuffer) { self.pixelBuffer = pixelBuffer }
    var featureNames: Set<String> { ["image"] }
    func featureValue(for featureName: String) -> MLFeatureValue? {
        featureName == "image" ? MLFeatureValue(pixelBuffer: pixelBuffer) : nil
    }
}
