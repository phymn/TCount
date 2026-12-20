import Foundation

public struct DepthSample: Equatable, Sendable {
    public var medianMeters: Float
    public var meanMeters: Float
    public var stdDev: Float
    public var validFraction: Float
    public var meanConfidence: Float
    public var surroundMedian: Float?

    public init(
        medianMeters: Float,
        meanMeters: Float,
        stdDev: Float,
        validFraction: Float,
        meanConfidence: Float,
        surroundMedian: Float?
    ) {
        self.medianMeters = medianMeters
        self.meanMeters = meanMeters
        self.stdDev = stdDev
        self.validFraction = validFraction
        self.meanConfidence = meanConfidence
        self.surroundMedian = surroundMedian
    }
}

public enum DepthFusion {
    public static let minHumanHeight: Float = 0.32
    public static let maxHumanHeight: Float = 2.40
    public static let minHeadWidth: Float = 0.10
    public static let maxHeadWidth: Float = 0.42
    public static let minShoulderWidth: Float = 0.22
    public static let maxShoulderWidth: Float = 2.10
    public static let minPersonShortSide: Float = 0.18
    public static let maxPersonLongSide: Float = 2.40
    public static let planarStdDev: Float = 0.028
    public static let closerThanBackground: Float = 0.05

    /// Sample depth inside an RGB box. Depth may be lower resolution than RGB.
    public static func sample(
        box: Box,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap,
        minConfidence: UInt8 = 1
    ) -> DepthSample? {
        guard depth.isValid, rgbWidth > 0, rgbHeight > 0 else { return nil }
        let x0 = Int(floor(box.x / Float(rgbWidth) * Float(depth.width)))
        let y0 = Int(floor(box.y / Float(rgbHeight) * Float(depth.height)))
        let x1 = Int(ceil(box.maxX / Float(rgbWidth) * Float(depth.width)))
        let y1 = Int(ceil(box.maxY / Float(rgbHeight) * Float(depth.height)))
        var values: [Float] = []
        var confSum: Float = 0
        var confN: Float = 0
        let xa = max(0, min(depth.width - 1, x0))
        let ya = max(0, min(depth.height - 1, y0))
        let xb = max(0, min(depth.width, x1))
        let yb = max(0, min(depth.height, y1))
        let total = max(1, (xb - xa) * (yb - ya))
        for y in ya..<yb {
            for x in xa..<xb {
                let c = depth.confidenceValue(x: x, y: y)
                confSum += Float(c)
                confN += 1
                if c < minConfidence { continue }
                if let z = depth.value(x: x, y: y) {
                    values.append(z)
                }
            }
        }
        guard values.count >= 4 else { return nil }
        values.sort()
        let median = values[values.count / 2]
        let mean = values.reduce(0, +) / Float(values.count)
        var varSum: Float = 0
        for v in values {
            let d = v - mean
            varSum += d * d
        }
        let std = (varSum / Float(values.count)).squareRoot()
        let surround = surroundMedian(
            box: box,
            rgbWidth: rgbWidth,
            rgbHeight: rgbHeight,
            depth: depth,
            minConfidence: minConfidence
        )
        return DepthSample(
            medianMeters: median,
            meanMeters: mean,
            stdDev: std,
            validFraction: Float(values.count) / Float(total),
            meanConfidence: confN > 0 ? (confSum / confN) / 2 : 0,
            surroundMedian: surround
        )
    }

    public static func metricSize(box: Box, depthMeters: Float, intrinsics: CameraIntrinsics) -> (width: Float, height: Float) {
        let w = box.width * depthMeters / max(intrinsics.fx, 1)
        let h = box.height * depthMeters / max(intrinsics.fy, 1)
        return (w, h)
    }

    public static func isHumanScale(kind: DetectionKind, metricWidth: Float, metricHeight: Float) -> Bool {
        switch kind {
        case .head:
            return metricWidth >= minHeadWidth && metricWidth <= maxHeadWidth
                && metricHeight >= minHeadWidth && metricHeight <= maxHeadWidth * 1.4
        case .person:
            // Landscape buffers, seated, reclining, and upper-body boxes swap which
            // side is "height". Judge the long/short sides instead of an upright pose.
            let longSide = max(metricWidth, metricHeight)
            let shortSide = min(metricWidth, metricHeight)
            let longOK = longSide >= minHumanHeight && longSide <= maxPersonLongSide
            let shortOK = shortSide >= minPersonShortSide && shortSide <= maxShoulderWidth
            let notTiny = metricWidth >= 0.16 && metricHeight >= 0.16
            let notWall = metricWidth <= maxShoulderWidth && metricHeight <= maxHumanHeight
            return longOK && shortOK && notTiny && notWall
        }
    }

    /// Flat posters / TV people sit on a plane and match nearby background depth.
    public static func isPlanarPoster(sample: DepthSample) -> Bool {
        guard sample.validFraction > 0.35 else { return false }
        let flat = sample.stdDev < planarStdDev
        if let surround = sample.surroundMedian {
            let closer = surround - sample.medianMeters
            if closer >= closerThanBackground {
                return false
            }
            return flat && abs(surround - sample.medianMeters) < 0.12
        }
        return flat && sample.stdDev < planarStdDev * 0.6
    }

    /// Attach depth, reject posters and impossible metric sizes. RGB-only boxes pass through.
    public static func fuse(
        detections: [Detection],
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap?,
        intrinsics: CameraIntrinsics?
    ) -> [Detection] {
        guard let depth, depth.isValid, let intrinsics else {
            return detections
        }
        let scaled = intrinsics.scaled(toWidth: rgbWidth, height: rgbHeight)
        return detections.map { det in
            var out = det
            guard let sample = sample(box: det.box, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) else {
                return out
            }
            out.depthMeters = sample.medianMeters
            out.depthStdDev = sample.stdDev
            out.meanConfidence = sample.meanConfidence
            let size = metricSize(box: det.box, depthMeters: sample.medianMeters, intrinsics: scaled)
            out.metricWidth = size.width
            out.metricHeight = size.height
            let frameArea = Float(max(rgbWidth * rgbHeight, 1))
            let fillsFrame = det.box.area / frameArea >= 0.28
            let closeUp = sample.medianMeters >= 0.35 && sample.medianMeters <= 1.20
            // A person ~0.7 m from the lens can fill the frame and look locally flat.
            if (closeUp || fillsFrame) && det.kind == .person {
                return out
            }
            // LiDAR annotates people. It must not discard a clear YOLO person when
            // depth is flat, noisy, or beyond the sensor's reliable range.
            let clearYOLO = det.source == .coreML && det.score >= 0.25
            let depthReliable = sample.medianMeters >= 0.35 && sample.medianMeters <= 4.5
                && sample.meanConfidence >= 0.5
            if !clearYOLO, isPlanarPoster(sample: sample) {
                out.isPlanar = true
                out.rejectedReason = "planar-background"
                return out
            }
            if !clearYOLO, depthReliable,
               !isHumanScale(kind: det.kind, metricWidth: size.width, metricHeight: size.height) {
                out.rejectedReason = "non-human-scale"
                return out
            }
            return out
        }
    }

    /// Split a merged RGB box when two depth modes are separated by a body-scale gap.
    public static func splitOverlapping(
        detections: [Detection],
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap?
    ) -> [Detection] {
        guard let depth, depth.isValid else { return detections }
        var result: [Detection] = []
        for det in detections where det.isAccepted {
            if let split = splitIfBimodal(det, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
                result.append(contentsOf: split)
            } else {
                result.append(det)
            }
        }
        result.append(contentsOf: detections.filter { !$0.isAccepted })
        return suppressDuplicates(result)
    }

    public static func suppressDuplicates(_ detections: [Detection], iouThreshold: Float = 0.65) -> [Detection] {
        mergeOverlappingPeople(detections, iouThreshold: min(iouThreshold, 0.25), containmentThreshold: 0.45)
    }

    /// Keep one box per person across full-body, upper-body, and pose hits.
    public static func mergeOverlappingPeople(
        _ detections: [Detection],
        iouThreshold: Float = 0.25,
        containmentThreshold: Float = 0.45
    ) -> [Detection] {
        let ordered = detections.sorted { lhs, rhs in
            if lhs.source.isRectangle != rhs.source.isRectangle {
                return lhs.source.isRectangle && !rhs.source.isRectangle
            }
            return lhs.score > rhs.score
        }
        var kept: [Detection] = []
        for det in ordered {
            let overlap = kept.contains { other in
                samePerson(other, det, iouThreshold: iouThreshold, containmentThreshold: containmentThreshold)
            }
            if !overlap { kept.append(det) }
        }
        return kept
    }

    public static func samePerson(
        _ a: Detection,
        _ b: Detection,
        iouThreshold: Float = 0.25,
        containmentThreshold: Float = 0.45
    ) -> Bool {
        guard a.kind == b.kind, depthCompatible(a.depthMeters, b.depthMeters) else { return false }
        let iou = a.box.iou(b.box)
        let contained = a.box.intersectionOverMin(b.box)
        // YOLO already ran NMS. Two Core ML boxes are the same person only when they overlap heavily.
        if a.source == .coreML && b.source == .coreML {
            return iou >= 0.45 || contained >= 0.70
        }
        let overlaps = iou >= 0.15 || contained >= 0.30
        if overlaps, let wa = a.world, let wb = b.world, wa.distance(to: wb) < 0.55 {
            return true
        }
        let maxSide = max(max(a.box.width, a.box.height), max(b.box.width, b.box.height))
        let centerClose = a.box.center.distance(to: b.box.center) < 0.35 * max(maxSide, 1)
        return iou >= iouThreshold || contained >= containmentThreshold || (overlaps && centerClose)
    }

    public static func depthCompatible(_ a: Float?, _ b: Float?, gate: Float = 0.55) -> Bool {
        guard let a, let b else { return true }
        return abs(a - b) <= gate
    }

    /// Project a depth pixel into RGB pixel coordinates (normalized alignment).
    public static func rgbPoint(
        depthX: Int,
        depthY: Int,
        depth: DepthMap,
        rgbWidth: Int,
        rgbHeight: Int
    ) -> Point2 {
        let u = (Float(depthX) + 0.5) / Float(max(depth.width, 1)) * Float(rgbWidth)
        let v = (Float(depthY) + 0.5) / Float(max(depth.height, 1)) * Float(rgbHeight)
        return Point2(x: u, y: v)
    }

    public static func depthPoint(
        rgbX: Float,
        rgbY: Float,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap
    ) -> (x: Int, y: Int) {
        let x = Int((rgbX / Float(max(rgbWidth, 1))) * Float(depth.width))
        let y = Int((rgbY / Float(max(rgbHeight, 1))) * Float(depth.height))
        return (min(max(0, x), depth.width - 1), min(max(0, y), depth.height - 1))
    }

    private static func surroundMedian(
        box: Box,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap,
        minConfidence: UInt8
    ) -> Float? {
        let padX = box.width * 0.18
        let padY = box.height * 0.12
        let outer = Box(
            x: box.x - padX,
            y: box.y - padY,
            width: box.width + padX * 2,
            height: box.height + padY * 2
        )
        let x0 = Int(floor(outer.x / Float(rgbWidth) * Float(depth.width)))
        let y0 = Int(floor(outer.y / Float(rgbHeight) * Float(depth.height)))
        let x1 = Int(ceil(outer.maxX / Float(rgbWidth) * Float(depth.width)))
        let y1 = Int(ceil(outer.maxY / Float(rgbHeight) * Float(depth.height)))
        let ix0 = Int(floor(box.x / Float(rgbWidth) * Float(depth.width)))
        let iy0 = Int(floor(box.y / Float(rgbHeight) * Float(depth.height)))
        let ix1 = Int(ceil(box.maxX / Float(rgbWidth) * Float(depth.width)))
        let iy1 = Int(ceil(box.maxY / Float(rgbHeight) * Float(depth.height)))
        var values: [Float] = []
        for y in max(0, y0)..<min(depth.height, y1) {
            for x in max(0, x0)..<min(depth.width, x1) {
                if x >= ix0, x < ix1, y >= iy0, y < iy1 { continue }
                if depth.confidenceValue(x: x, y: y) < minConfidence { continue }
                if let z = depth.value(x: x, y: y) { values.append(z) }
            }
        }
        guard values.count >= 4 else { return nil }
        values.sort()
        return values[values.count / 2]
    }

    private static func splitIfBimodal(
        _ det: Detection,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap
    ) -> [Detection]? {
        guard det.box.width > 12, det.box.height > 12 else { return nil }
        let x0 = max(0, Int(floor(det.box.x / Float(rgbWidth) * Float(depth.width))))
        let y0 = max(0, Int(floor(det.box.y / Float(rgbHeight) * Float(depth.height))))
        let x1 = min(depth.width, Int(ceil(det.box.maxX / Float(rgbWidth) * Float(depth.width))))
        let y1 = min(depth.height, Int(ceil(det.box.maxY / Float(rgbHeight) * Float(depth.height))))
        var samples: [(x: Int, z: Float)] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                if let z = depth.value(x: x, y: y) {
                    samples.append((x, z))
                }
            }
        }
        guard samples.count >= 16 else { return nil }
        let zs = samples.map(\.z).sorted()
        let zLo = zs[zs.count / 4]
        let zHi = zs[(zs.count * 3) / 4]
        // Furniture in front of or behind one person often spans >0.40 m.
        // Only split when two side-by-side clusters are clearly separate people.
        guard zHi - zLo >= 0.55 else { return nil }

        let mid = (zLo + zHi) * 0.5
        let near = samples.filter { $0.z <= mid }
        let far = samples.filter { $0.z > mid }
        guard near.count >= 6, far.count >= 6 else { return nil }
        let boxW = max(1, x1 - x0)
        let nearMin = near.map(\.x).min() ?? x0
        let nearMax = near.map(\.x).max() ?? x0
        let farMin = far.map(\.x).min() ?? x0
        let farMax = far.map(\.x).max() ?? x0
        guard Float(nearMax - nearMin) >= Float(boxW) * 0.28,
              Float(farMax - farMin) >= Float(boxW) * 0.28 else { return nil }
        let nearX = Float(near.map(\.x).reduce(0, +)) / Float(near.count)
        let farX = Float(far.map(\.x).reduce(0, +)) / Float(far.count)
        guard abs(nearX - farX) >= Float(boxW) * 0.38 else { return nil }

        func box(for cluster: [(x: Int, z: Float)], scoreScale: Float) -> Detection {
            let xs = cluster.map(\.x)
            let minX = xs.min() ?? x0
            let maxX = xs.max() ?? x1
            let rgbX = Float(minX) / Float(depth.width) * Float(rgbWidth)
            let rgbMaxX = Float(maxX + 1) / Float(depth.width) * Float(rgbWidth)
            var copy = det
            copy.box = Box(x: rgbX, y: det.box.y, width: max(4, rgbMaxX - rgbX), height: det.box.height)
            copy.score = det.score * scoreScale
            let median = cluster.map(\.z).sorted()[cluster.count / 2]
            copy.depthMeters = median
            return copy
        }

        return [box(for: near, scoreScale: 0.96), box(for: far, scoreScale: 0.92)]
    }
}
