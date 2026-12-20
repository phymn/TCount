import Foundation

public struct DensityEstimate: Equatable, Sendable {
    public var count: Int
    public var peakCount: Int
    public var occupancy: Float
    public var crowded: Bool

    public init(count: Int, peakCount: Int, occupancy: Float, crowded: Bool) {
        self.count = count
        self.peakCount = peakCount
        self.occupancy = occupancy
        self.crowded = crowded
    }

    public static let empty = DensityEstimate(count: 0, peakCount: 0, occupancy: 0, crowded: false)
}

/// Depth-assisted crowd density: people appear as closer-than-background peaks.
public enum DensityEstimator {
    public static func estimate(
        depth: DepthMap,
        rgbWidth: Int,
        rgbHeight: Int,
        intrinsics: CameraIntrinsics,
        detections: [Detection]
    ) -> DensityEstimate {
        guard depth.isValid else { return .empty }
        let scaled = intrinsics.scaled(toWidth: depth.width, height: depth.height)
        let stride = 4
        let gridW = max(1, (depth.width + stride - 1) / stride)
        let gridH = max(1, (depth.height + stride - 1) / stride)
        var closer = Array(repeating: Float(0), count: gridW * gridH)
        var scratch = Array(repeating: Float(0), count: 49)
        let radius = 3
        for gy in 0..<gridH {
            let y = min(depth.height - 1, gy * stride)
            for gx in 0..<gridW {
                let x = min(depth.width - 1, gx * stride)
                guard let z = depth.value(x: x, y: y) else { continue }
                var count = 0
                for yy in max(0, y - radius)...min(depth.height - 1, y + radius) {
                    for xx in max(0, x - radius)...min(depth.width - 1, x + radius) {
                        if let n = depth.value(x: xx, y: yy), count < scratch.count {
                            scratch[count] = n
                            count += 1
                        }
                    }
                }
                guard count >= 6 else { continue }
                scratch[0..<count].sort()
                let surround = scratch[(count * 3) / 4]
                let delta = surround - z
                if delta > 0.16 {
                    closer[gy * gridW + gx] = delta
                }
            }
        }

        var peaks: [(x: Int, y: Int, z: Float)] = []
        for gy in 1..<max(1, gridH - 1) {
            for gx in 1..<max(1, gridW - 1) {
                let v = closer[gy * gridW + gx]
                guard v > 0.18 else { continue }
                var isMax = true
                for yy in (gy - 1)...(gy + 1) {
                    for xx in (gx - 1)...(gx + 1) where !(xx == gx && yy == gy) {
                        if closer[yy * gridW + xx] > v { isMax = false }
                    }
                }
                let x = min(depth.width - 1, gx * stride)
                let y = min(depth.height - 1, gy * stride)
                if isMax, let z = depth.value(x: x, y: y) {
                    peaks.append((x, y, z))
                }
            }
        }

        // Non-maximum suppression using a ~0.38 m shoulder spacing at each peak's depth.
        peaks.sort { $0.z < $1.z }
        var kept: [(x: Int, y: Int, z: Float)] = []
        for peak in peaks {
            let spacingPx = max(2, 0.38 * scaled.fx / max(peak.z, 0.3))
            let tooClose = kept.contains { other in
                let dx = Float(peak.x - other.x)
                let dy = Float(peak.y - other.y)
                return (dx * dx + dy * dy).squareRoot() < spacingPx && abs(peak.z - other.z) < 0.45
            }
            if !tooClose { kept.append(peak) }
        }

        let occupied = closer.filter { $0 > 0.18 }.count
        let occupancy = Float(occupied) / Float(max(1, gridW * gridH))
        let accepted = detections.filter(\.isAccepted).count
        let overlap = crowdingScore(detections.filter(\.isAccepted))
        let crowded = accepted >= 8 && overlap >= 0.35 && occupancy > 0.12
        let peakCount = kept.count
        // Prefer peaks, but never fall far below confident discrete detections.
        let count = max(peakCount, crowded ? Int((Float(peakCount) * 0.65 + Float(accepted) * 0.35).rounded()) : accepted)
        return DensityEstimate(count: count, peakCount: peakCount, occupancy: occupancy, crowded: crowded)
    }

    public static func crowdingScore(_ detections: [Detection]) -> Float {
        guard detections.count >= 2 else { return 0 }
        var hits = 0
        var pairs = 0
        for i in 0..<detections.count {
            for j in (i + 1)..<detections.count {
                pairs += 1
                if detections[i].box.intersectionOverMin(detections[j].box) > 0.18 {
                    hits += 1
                }
            }
        }
        return pairs > 0 ? Float(hits) / Float(pairs) : 0
    }
}
