import Foundation

/// Constant-velocity Kalman filter on ByteTrack's (cx, cy, aspect, height) state.
public struct KalmanBoxFilter: Equatable, Sendable {
    public private(set) var mean: [Float] // 8
    public private(set) var covariance: [Float] // 8x8 row-major

    private static let stdWeightPosition: Float = 1 / 20
    private static let stdWeightVelocity: Float = 1 / 160

    public init(box: Box) {
        let cx = box.midX
        let cy = box.midY
        let a = box.height > 1 ? box.width / box.height : 0.5
        let h = max(box.height, 1)
        mean = [cx, cy, a, h, 0, 0, 0, 0]
        covariance = Self.initialCovariance(height: h)
    }

    public var box: Box {
        let h = max(mean[3], 1)
        let w = max(mean[2] * h, 1)
        return Box(x: mean[0] - w * 0.5, y: mean[1] - h * 0.5, width: w, height: h)
    }

    public var velocityX: Float { mean[4] }
    public var velocityY: Float { mean[5] }
    public var speed: Float {
        (mean[4] * mean[4] + mean[5] * mean[5]).squareRoot()
    }

    public mutating func predict() {
        // Damp velocity so handheld jitter does not throw the predicted box off the person.
        for i in 4..<8 {
            mean[i] *= 0.86
        }
        // x' = F x with F = I + dt on velocity (dt = 1 frame)
        for i in 0..<4 {
            mean[i] += mean[i + 4]
        }
        let h = max(mean[3], 1)
        let std = [
            Self.stdWeightPosition * h,
            Self.stdWeightPosition * h,
            1e-2,
            Self.stdWeightPosition * h,
            Self.stdWeightVelocity * h,
            Self.stdWeightVelocity * h,
            1e-5,
            Self.stdWeightVelocity * h
        ]
        // P = F P F^T + Q. F is identity plus dt coupling pos<-vel.
        var next = covariance
        // Add velocity covariance into position block: P_pp += P_pv + P_vp + P_vv
        for i in 0..<4 {
            for j in 0..<4 {
                let pp = covariance[i * 8 + j]
                let pv = covariance[i * 8 + (j + 4)]
                let vp = covariance[(i + 4) * 8 + j]
                let vv = covariance[(i + 4) * 8 + (j + 4)]
                next[i * 8 + j] = pp + pv + vp + vv
                next[i * 8 + (j + 4)] = pv + vv
                next[(i + 4) * 8 + j] = vp + vv
            }
        }
        covariance = next
        for i in 0..<8 {
            covariance[i * 8 + i] += std[i] * std[i]
        }
    }

    public mutating func update(box: Box) {
        let z: [Float] = [
            box.midX,
            box.midY,
            box.height > 1 ? box.width / box.height : mean[2],
            max(box.height, 1)
        ]
        let h = max(mean[3], 1)
        let rStd: [Float] = [
            Self.stdWeightPosition * h,
            Self.stdWeightPosition * h,
            1e-1,
            Self.stdWeightPosition * h
        ]

        // Innovation covariance S = H P H^T + R  (H picks first 4 state dims)
        var s = Array(repeating: Float(0), count: 16)
        for i in 0..<4 {
            for j in 0..<4 {
                s[i * 4 + j] = covariance[i * 8 + j]
            }
            s[i * 4 + i] += rStd[i] * rStd[i]
        }
        guard let sInv = invert4x4(s) else { return }

        // K = P H^T S^-1   (8x4)
        var k = Array(repeating: Float(0), count: 32)
        for i in 0..<8 {
            for j in 0..<4 {
                var sum: Float = 0
                for t in 0..<4 {
                    sum += covariance[i * 8 + t] * sInv[t * 4 + j]
                }
                k[i * 4 + j] = sum
            }
        }

        var innovation = [Float](repeating: 0, count: 4)
        for i in 0..<4 {
            innovation[i] = z[i] - mean[i]
        }
        for i in 0..<8 {
            var delta: Float = 0
            for j in 0..<4 {
                delta += k[i * 4 + j] * innovation[j]
            }
            mean[i] += delta
        }

        // P = (I - K H) P
        var next = covariance
        for i in 0..<8 {
            for j in 0..<8 {
                var sum: Float = 0
                for t in 0..<4 {
                    sum += k[i * 4 + t] * covariance[t * 8 + j]
                }
                next[i * 8 + j] = covariance[i * 8 + j] - sum
            }
        }
        covariance = next
    }

    public mutating func shift(dx: Float, dy: Float) {
        mean[0] += dx
        mean[1] += dy
    }

    private static func initialCovariance(height: Float) -> [Float] {
        let h = max(height, 1)
        let std: [Float] = [
            2 * stdWeightPosition * h,
            2 * stdWeightPosition * h,
            1e-2,
            2 * stdWeightPosition * h,
            10 * stdWeightVelocity * h,
            10 * stdWeightVelocity * h,
            1e-5,
            10 * stdWeightVelocity * h
        ]
        var cov = Array(repeating: Float(0), count: 64)
        for i in 0..<8 {
            cov[i * 8 + i] = std[i] * std[i]
        }
        return cov
    }
}

private func invert4x4(_ m: [Float]) -> [Float]? {
    // Gauss-Jordan on a 4x4.
    var a = Array(repeating: Array(repeating: Float(0), count: 8), count: 4)
    for i in 0..<4 {
        for j in 0..<4 {
            a[i][j] = m[i * 4 + j]
        }
        a[i][i + 4] = 1
    }
    for col in 0..<4 {
        var pivot = col
        var best = abs(a[col][col])
        for row in (col + 1)..<4 {
            let v = abs(a[row][col])
            if v > best {
                best = v
                pivot = row
            }
        }
        if best < 1e-12 { return nil }
        if pivot != col { a.swapAt(pivot, col) }
        let diag = a[col][col]
        for j in 0..<8 { a[col][j] /= diag }
        for row in 0..<4 where row != col {
            let factor = a[row][col]
            for j in 0..<8 { a[row][j] -= factor * a[col][j] }
        }
    }
    var inv = Array(repeating: Float(0), count: 16)
    for i in 0..<4 {
        for j in 0..<4 {
            inv[i * 4 + j] = a[i][j + 4]
        }
    }
    return inv
}
