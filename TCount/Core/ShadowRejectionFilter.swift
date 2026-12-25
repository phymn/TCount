import Foundation

/// Rejects flat shadows and reflections before they reach the tracker.
/// LiDAR uses a fixed sample grid. The no-LiDAR path only looks at already-computed luma.
public enum ShadowRejectionFilter {
    public static let reliableNear: Float = 0.40
    public static let reliableFar: Float = 4.80
    public static let minProtrusionMedian: Float = 0.07
    public static let minProtrusionP90: Float = 0.10
    public static let maxPlanarRMS: Float = 0.04
    public static let maxBorderPlaneRMS: Float = 0.06
    public static let minBorderSamples = 8
    public static let minInteriorSamples = 12
    public static let visualScoreCeiling: Float = 0.55
    public static let darkLuma: Float = 0.10
    public static let flatLumaVariance: Float = 0.0012

    public static func apply(
        detections: [Detection],
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap?
    ) -> [Detection] {
        detections.map { det in
            guard det.isAccepted else { return det }
            if shouldReject(
                det,
                rgbWidth: rgbWidth,
                rgbHeight: rgbHeight,
                depth: depth
            ) {
                var out = det
                out.isPlanar = true
                out.rejectedReason = "shadow-or-reflection"
                return out
            }
            return det
        }
    }

    public static func shouldReject(
        _ detection: Detection,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap?
    ) -> Bool {
        if let depth, depth.isValid, rgbWidth > 0, rgbHeight > 0,
           lidarRejects(detection, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
            return true
        }
        return visualShadow(detection)
    }

    private static func visualShadow(_ detection: Detection) -> Bool {
        guard detection.score < visualScoreCeiling else { return false }
        guard let mean = detection.interiorLumaMean, let variance = detection.interiorLumaVariance else {
            return false
        }
        return mean < darkLuma && variance < flatLumaVariance
    }

    private static func lidarRejects(
        _ detection: Detection,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap
    ) -> Bool {
        let box = detection.box
        let interior = sampleGrid(
            box: box,
            rgbWidth: rgbWidth,
            rgbHeight: rgbHeight,
            depth: depth,
            columns: 5,
            rows: 5,
            inset: 0.2
        )
        let border = borderSamples(
            box: box,
            rgbWidth: rgbWidth,
            rgbHeight: rgbHeight,
            depth: depth
        )
        guard interior.count >= minInteriorSamples, border.count >= minBorderSamples else { return false }

        let borderDepths = border.map(\.z).sorted()
        let range = borderDepths[borderDepths.count / 2]
        guard range >= reliableNear, range <= reliableFar else { return false }
        guard let plane = fitPlane(border) else { return false }
        let borderRMS = rms(border, plane: plane)
        // Nearby people break the wall/floor plane. Do not reject on that evidence.
        guard borderRMS < maxBorderPlaneRMS else { return false }

        var protrusions: [Float] = []
        protrusions.reserveCapacity(interior.count)
        var residual: Float = 0
        for sample in interior {
            let expected = plane.z(u: sample.u, v: sample.v)
            let relief = expected - sample.z
            protrusions.append(relief)
            residual += relief * relief
        }
        protrusions.sort()
        let median = protrusions[protrusions.count / 2]
        let p90Index = min(protrusions.count - 1, Int(Float(protrusions.count - 1) * 0.90))
        let p90 = protrusions[p90Index]
        let interiorRMS = (residual / Float(interior.count)).squareRoot()
        return median < minProtrusionMedian
            && p90 < minProtrusionP90
            && interiorRMS < maxPlanarRMS
    }

    private struct Sample {
        var u: Float
        var v: Float
        var z: Float
    }

    private struct Plane {
        var a: Float
        var b: Float
        var c: Float
        func z(u: Float, v: Float) -> Float { a * u + b * v + c }
    }

    private static func sampleGrid(
        box: Box,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap,
        columns: Int,
        rows: Int,
        inset: Float
    ) -> [Sample] {
        var samples: [Sample] = []
        samples.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let ty = inset + (1 - 2 * inset) * (Float(row) + 0.5) / Float(rows)
            for col in 0..<columns {
                let tx = inset + (1 - 2 * inset) * (Float(col) + 0.5) / Float(columns)
                let rgbX = box.x + box.width * tx
                let rgbY = box.y + box.height * ty
                if let sample = sample(rgbX: rgbX, rgbY: rgbY, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
                    samples.append(sample)
                }
            }
        }
        return samples
    }

    private static func borderSamples(
        box: Box,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap
    ) -> [Sample] {
        let outside = max(2, min(box.width, box.height) * 0.08)
        var samples: [Sample] = []
        samples.reserveCapacity(15)
        for i in 0..<5 {
            let t = (Float(i) + 0.5) / 5
            let y = box.y + box.height * t
            let x = box.x + box.width * t
            if let left = sample(rgbX: box.x - outside, rgbY: y, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
                samples.append(left)
            }
            if let right = sample(rgbX: box.maxX + outside, rgbY: y, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
                samples.append(right)
            }
            if let top = sample(rgbX: x, rgbY: box.y - outside, rgbWidth: rgbWidth, rgbHeight: rgbHeight, depth: depth) {
                samples.append(top)
            }
        }
        return samples
    }

    private static func sample(
        rgbX: Float,
        rgbY: Float,
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap
    ) -> Sample? {
        let x = Int((rgbX / Float(rgbWidth) * Float(depth.width)).rounded())
        let y = Int((rgbY / Float(rgbHeight) * Float(depth.height)).rounded())
        guard depth.confidenceValue(x: x, y: y) >= 1, let z = depth.value(x: x, y: y) else { return nil }
        guard z >= reliableNear * 0.5, z <= reliableFar * 1.25 else { return nil }
        return Sample(u: Float(x), v: Float(y), z: z)
    }

    private static func fitPlane(_ samples: [Sample]) -> Plane? {
        guard samples.count >= 3 else { return nil }
        var uu: Float = 0, uv: Float = 0, u1: Float = 0
        var vv: Float = 0, v1: Float = 0, n: Float = 0
        var uz: Float = 0, vz: Float = 0, z1: Float = 0
        for s in samples {
            uu += s.u * s.u
            uv += s.u * s.v
            u1 += s.u
            vv += s.v * s.v
            v1 += s.v
            n += 1
            uz += s.u * s.z
            vz += s.v * s.z
            z1 += s.z
        }
        let matrix = [uu, uv, u1, uv, vv, v1, u1, v1, n]
        let rhs = [uz, vz, z1]
        guard let solution = solve3(matrix, rhs) else { return nil }
        return Plane(a: solution[0], b: solution[1], c: solution[2])
    }

    private static func rms(_ samples: [Sample], plane: Plane) -> Float {
        var sum: Float = 0
        for s in samples {
            let d = s.z - plane.z(u: s.u, v: s.v)
            sum += d * d
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    private static func solve3(_ m: [Float], _ b: [Float]) -> [Float]? {
        var a = [
            [m[0], m[1], m[2], b[0]],
            [m[3], m[4], m[5], b[1]],
            [m[6], m[7], m[8], b[2]]
        ]
        for col in 0..<3 {
            var pivot = col
            var best = abs(a[col][col])
            for row in (col + 1)..<3 where abs(a[row][col]) > best {
                best = abs(a[row][col])
                pivot = row
            }
            if best < 1e-4 { return nil }
            if pivot != col { a.swapAt(pivot, col) }
            let div = a[col][col]
            for j in col..<4 { a[col][j] /= div }
            for row in 0..<3 where row != col {
                let factor = a[row][col]
                for j in col..<4 { a[row][j] -= factor * a[col][j] }
            }
        }
        return [a[0][3], a[1][3], a[2][3]]
    }
}
