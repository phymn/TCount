import Foundation

public struct YOLORawBox: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float
    public var score: Float
    public var classIndex: Int

    public init(x: Float, y: Float, width: Float, height: Float, score: Float, classIndex: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.score = score
        self.classIndex = classIndex
    }
}

/// Decodes raw YOLO tensors when a Core ML export does not emit Vision observations.
public enum YOLOPersonDecoder {
    public static let personClass = 0

    /// `values` is row-major. Supports `[N, 6]` (`x1,y1,x2,y2,score,class`) and
    /// `[1, 84, N]` / `[84, N]` center-size COCO layouts. Coordinates may be pixels or 0...1.
    public static func decode(
        values: [Float],
        shape: [Int],
        imageWidth: Float,
        imageHeight: Float,
        confidence: Float = 0.30,
        iouThreshold: Float = 0.45
    ) -> [YOLORawBox] {
        let boxes: [YOLORawBox]
        if shape.count == 2, shape[1] == 6 {
            boxes = decodeNMSRows(values, count: shape[0], imageWidth: imageWidth, imageHeight: imageHeight, confidence: confidence)
        } else if shape.count == 3, shape[2] == 6 {
            boxes = decodeNMSRows(values, count: shape[1], imageWidth: imageWidth, imageHeight: imageHeight, confidence: confidence)
        } else {
            boxes = decodeCenterSize(values, shape: shape, imageWidth: imageWidth, imageHeight: imageHeight, confidence: confidence)
        }
        return nms(boxes.filter { $0.classIndex == personClass && $0.score >= confidence }, iouThreshold: iouThreshold)
    }

    /// Ultralytics Core ML NMS emits `coordinates` `[N, 4]` (normalized xywh) and
    /// `confidence` `[N, classes]`.
    public static func decodeCoordinatesConfidence(
        coordinates: [Float],
        coordinateShape: [Int],
        confidence: [Float],
        confidenceShape: [Int],
        imageWidth: Float,
        imageHeight: Float,
        confidenceThreshold: Float = 0.30,
        iouThreshold: Float = 0.45
    ) -> [YOLORawBox] {
        let count: Int
        if coordinateShape.count == 3 {
            count = coordinateShape[1]
        } else if coordinateShape.count == 2 {
            count = coordinateShape[0]
        } else {
            return []
        }
        let classes: Int
        if confidenceShape.count == 3 {
            classes = confidenceShape[2]
        } else if confidenceShape.count == 2 {
            classes = confidenceShape[1]
        } else {
            classes = 80
        }
        var boxes: [YOLORawBox] = []
        for i in 0..<count {
            let cbase = i * 4
            guard cbase + 3 < coordinates.count else { break }
            var best: Float = 0
            var bestClass = 0
            for c in 0..<classes {
                let idx = i * classes + c
                guard idx < confidence.count else { break }
                if confidence[idx] > best {
                    best = confidence[idx]
                    bestClass = c
                }
            }
            guard bestClass == personClass, best >= confidenceThreshold else { continue }
            let cx = coordinates[cbase]
            let cy = coordinates[cbase + 1]
            let w = coordinates[cbase + 2]
            let h = coordinates[cbase + 3]
            boxes.append(normalizedBox(
                x1: cx - w * 0.5, y1: cy - h * 0.5, x2: cx + w * 0.5, y2: cy + h * 0.5,
                score: best, classIndex: bestClass, imageWidth: imageWidth, imageHeight: imageHeight
            ))
        }
        return nms(boxes, iouThreshold: iouThreshold)
    }

    public static func nms(_ boxes: [YOLORawBox], iouThreshold: Float) -> [YOLORawBox] {
        let ordered = boxes.sorted { $0.score > $1.score }
        var kept: [YOLORawBox] = []
        for box in ordered {
            let candidate = Box(x: box.x, y: box.y, width: box.width, height: box.height)
            let overlaps = kept.contains {
                Box(x: $0.x, y: $0.y, width: $0.width, height: $0.height).iou(candidate) >= iouThreshold
            }
            if !overlaps { kept.append(box) }
        }
        return kept
    }

    private static func decodeNMSRows(
        _ values: [Float],
        count: Int,
        imageWidth: Float,
        imageHeight: Float,
        confidence: Float
    ) -> [YOLORawBox] {
        var out: [YOLORawBox] = []
        for i in 0..<count {
            let base = i * 6
            guard base + 5 < values.count else { break }
            let score = values[base + 4]
            let cls = Int(values[base + 5].rounded())
            guard score >= confidence, cls == personClass else { continue }
            out.append(normalizedBox(
                x1: values[base], y1: values[base + 1], x2: values[base + 2], y2: values[base + 3],
                score: score, classIndex: cls, imageWidth: imageWidth, imageHeight: imageHeight
            ))
        }
        return out
    }

    private static func decodeCenterSize(
        _ values: [Float],
        shape: [Int],
        imageWidth: Float,
        imageHeight: Float,
        confidence: Float
    ) -> [YOLORawBox] {
        // Layout [1, 84, N] or [84, N]: 4 box channels + 80 class scores.
        let channels: Int
        let anchors: Int
        if shape.count == 3 {
            channels = shape[1]
            anchors = shape[2]
        } else if shape.count == 2 {
            channels = shape[0]
            anchors = shape[1]
        } else {
            return []
        }
        guard channels >= 5, anchors > 0, values.count >= channels * anchors else { return [] }
        var out: [YOLORawBox] = []
        for i in 0..<anchors {
            let cx = values[0 * anchors + i]
            let cy = values[1 * anchors + i]
            let w = values[2 * anchors + i]
            let h = values[3 * anchors + i]
            var bestScore: Float = 0
            var bestClass = 0
            for c in 4..<channels {
                let score = values[c * anchors + i]
                if score > bestScore {
                    bestScore = score
                    bestClass = c - 4
                }
            }
            guard bestClass == personClass, bestScore >= confidence else { continue }
            out.append(normalizedBox(
                x1: cx - w * 0.5, y1: cy - h * 0.5, x2: cx + w * 0.5, y2: cy + h * 0.5,
                score: bestScore, classIndex: bestClass, imageWidth: imageWidth, imageHeight: imageHeight
            ))
        }
        return out
    }

    private static func normalizedBox(
        x1: Float, y1: Float, x2: Float, y2: Float,
        score: Float, classIndex: Int,
        imageWidth: Float, imageHeight: Float
    ) -> YOLORawBox {
        let pixel = max(x2, y2) > 1.5
        let sx = pixel ? imageWidth : 1
        let sy = pixel ? imageHeight : 1
        let left = min(x1, x2) / max(sx, 1) * imageWidth
        let top = min(y1, y2) / max(sy, 1) * imageHeight
        let right = max(x1, x2) / max(sx, 1) * imageWidth
        let bottom = max(y1, y2) / max(sy, 1) * imageHeight
        return YOLORawBox(
            x: left,
            y: top,
            width: max(1, right - left),
            height: max(1, bottom - top),
            score: score,
            classIndex: classIndex
        )
    }
}
