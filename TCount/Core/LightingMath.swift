import Foundation

public struct LightingStats: Equatable, Sendable {
    public var mean: Float
    public var median: Float
    public var p05: Float
    public var p95: Float
    public var dynamicRange: Float
    public var shadowFraction: Float
    public var highlightFraction: Float
    public var mixedLighting: Bool
    public var colorCastR: Float
    public var colorCastG: Float
    public var colorCastB: Float
    public var flickerScore: Float
    public var veryDark: Bool
    public var veryBright: Bool

    public init(
        mean: Float,
        median: Float,
        p05: Float,
        p95: Float,
        dynamicRange: Float,
        shadowFraction: Float,
        highlightFraction: Float,
        mixedLighting: Bool,
        colorCastR: Float,
        colorCastG: Float,
        colorCastB: Float,
        flickerScore: Float,
        veryDark: Bool,
        veryBright: Bool
    ) {
        self.mean = mean
        self.median = median
        self.p05 = p05
        self.p95 = p95
        self.dynamicRange = dynamicRange
        self.shadowFraction = shadowFraction
        self.highlightFraction = highlightFraction
        self.mixedLighting = mixedLighting
        self.colorCastR = colorCastR
        self.colorCastG = colorCastG
        self.colorCastB = colorCastB
        self.flickerScore = flickerScore
        self.veryDark = veryDark
        self.veryBright = veryBright
    }
}

/// GPU-uniform friendly parameters produced from `LightingStats`.
public struct ToneParameters: Equatable, Sendable {
    public var gain: Float
    public var shadowLift: Float
    public var highlightCompress: Float
    public var localContrast: Float
    public var flickerCompensation: Float
    public var denoise: Float
    public var clipLimit: Float

    public init(
        gain: Float,
        shadowLift: Float,
        highlightCompress: Float,
        localContrast: Float,
        flickerCompensation: Float,
        denoise: Float,
        clipLimit: Float
    ) {
        self.gain = gain
        self.shadowLift = shadowLift
        self.highlightCompress = highlightCompress
        self.localContrast = localContrast
        self.flickerCompensation = flickerCompensation
        self.denoise = denoise
        self.clipLimit = clipLimit
    }
}

public enum LightingMath {
    public static func luma(r: Float, g: Float, b: Float) -> Float {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    public static func percentile(_ values: [Float], _ p: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let idx = clampf(p, 0, 1) * Float(sorted.count - 1)
        let lo = Int(idx)
        let hi = min(sorted.count - 1, lo + 1)
        let t = idx - Float(lo)
        return sorted[lo] * (1 - t) + sorted[hi] * t
    }

    /// Analyze a luma plane in 0...1 plus optional mean RGB (also 0...1).
    public static func analyze(
        luma: [Float],
        width: Int,
        height: Int,
        meanRGB: (Float, Float, Float)? = nil,
        previousMeans: [Float] = []
    ) -> LightingStats {
        precondition(luma.count == width * height || luma.isEmpty)
        let mean = luma.isEmpty ? 0 : luma.reduce(0, +) / Float(luma.count)
        let median = percentile(luma, 0.5)
        let p05 = percentile(luma, 0.05)
        let p95 = percentile(luma, 0.95)
        let shadows = luma.isEmpty ? 0 : Float(luma.filter { $0 < 0.18 }.count) / Float(luma.count)
        let highlights = luma.isEmpty ? 0 : Float(luma.filter { $0 > 0.88 }.count) / Float(luma.count)
        let range = p95 - p05
        let mixed = range > 0.55 && shadows > 0.08 && highlights > 0.05
        let rgb = meanRGB ?? (mean, mean, mean)
        let gray = max(1e-4, (rgb.0 + rgb.1 + rgb.2) / 3)
        var history = previousMeans
        history.append(mean)
        let flicker = flickerScore(history)
        return LightingStats(
            mean: mean,
            median: median,
            p05: p05,
            p95: p95,
            dynamicRange: range,
            shadowFraction: shadows,
            highlightFraction: highlights,
            mixedLighting: mixed,
            colorCastR: rgb.0 / gray,
            colorCastG: rgb.1 / gray,
            colorCastB: rgb.2 / gray,
            flickerScore: flicker,
            veryDark: median < 0.16,
            veryBright: median > 0.78
        )
    }

    /// Indoor LED / fluorescent flicker: high successive-mean oscillation.
    public static func flickerScore(_ means: [Float]) -> Float {
        guard means.count >= 4 else { return 0 }
        var diffs: [Float] = []
        diffs.reserveCapacity(means.count - 1)
        for i in 1..<means.count {
            diffs.append(abs(means[i] - means[i - 1]))
        }
        let meanDiff = diffs.reduce(0, +) / Float(diffs.count)
        var signChanges = 0
        for i in 2..<means.count {
            let a = means[i - 1] - means[i - 2]
            let b = means[i] - means[i - 1]
            if a * b < 0 { signChanges += 1 }
        }
        let oscillation = Float(signChanges) / Float(max(1, means.count - 2))
        return clampf(meanDiff * 8 * oscillation, 0, 1)
    }

    public static func toneParameters(for stats: LightingStats) -> ToneParameters {
        let target: Float = 0.46
        let gain = clampf(target / max(stats.median, 0.04), 0.65, 3.4)
        let shadowLift = clampf(stats.shadowFraction * 0.9 + (stats.veryDark ? 0.25 : 0), 0, 0.85)
        let highlightCompress = clampf(stats.highlightFraction * 1.1 + (stats.veryBright ? 0.2 : 0), 0, 0.9)
        let local = stats.mixedLighting ? 0.85 : clampf(0.35 + stats.dynamicRange * 0.4, 0.25, 0.75)
        let flickerComp = stats.flickerScore > 0.25 ? clampf(stats.flickerScore, 0, 0.6) : 0
        let denoise: Float = stats.veryDark ? 0.55 : (stats.mixedLighting ? 0.25 : 0.12)
        let clip: Float = stats.mixedLighting ? 3.2 : 2.2
        return ToneParameters(
            gain: gain,
            shadowLift: shadowLift,
            highlightCompress: highlightCompress,
            localContrast: local,
            flickerCompensation: flickerComp,
            denoise: denoise,
            clipLimit: clip
        )
    }

    /// CPU reference CLAHE on a 0...1 luma plane. Metal implements the same math on GPU.
    public static func clahe(
        luma: [Float],
        width: Int,
        height: Int,
        tilesX: Int = 8,
        tilesY: Int = 8,
        clipLimit: Float = 2.4,
        bins: Int = 64
    ) -> [Float] {
        guard width > 0, height > 0, luma.count == width * height else { return luma }
        let tx = max(1, tilesX)
        let ty = max(1, tilesY)
        var maps = Array(repeating: Array(repeating: Float(0), count: bins), count: tx * ty)

        for tileY in 0..<ty {
            for tileX in 0..<tx {
                let x0 = tileX * width / tx
                let x1 = (tileX + 1) * width / tx
                let y0 = tileY * height / ty
                let y1 = (tileY + 1) * height / ty
                var hist = Array(repeating: 0, count: bins)
                var count = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let v = clampf(luma[y * width + x], 0, 1)
                        let b = min(bins - 1, Int(v * Float(bins - 1) + 0.5))
                        hist[b] += 1
                        count += 1
                    }
                }
                let limit = max(1, Int(clipLimit * Float(count) / Float(bins)))
                var clipped = 0
                for i in 0..<bins where hist[i] > limit {
                    clipped += hist[i] - limit
                    hist[i] = limit
                }
                let redis = clipped / bins
                var leftover = clipped - redis * bins
                for i in 0..<bins {
                    hist[i] += redis
                    if leftover > 0 {
                        hist[i] += 1
                        leftover -= 1
                    }
                }
                var cdf = Array(repeating: Float(0), count: bins)
                var running = 0
                for i in 0..<bins {
                    running += hist[i]
                    cdf[i] = count > 0 ? Float(running) / Float(count) : 0
                }
                maps[tileY * tx + tileX] = cdf
            }
        }

        var out = Array(repeating: Float(0), count: luma.count)
        for y in 0..<height {
            let gy = (Float(y) + 0.5) / Float(height) * Float(ty) - 0.5
            let y0 = max(0, min(ty - 1, Int(floor(gy))))
            let y1 = min(ty - 1, y0 + 1)
            let wy = clampf(gy - Float(y0), 0, 1)
            for x in 0..<width {
                let gx = (Float(x) + 0.5) / Float(width) * Float(tx) - 0.5
                let x0 = max(0, min(tx - 1, Int(floor(gx))))
                let x1 = min(tx - 1, x0 + 1)
                let wx = clampf(gx - Float(x0), 0, 1)
                let v = clampf(luma[y * width + x], 0, 1)
                let b = min(bins - 1, Int(v * Float(bins - 1) + 0.5))
                let c00 = maps[y0 * tx + x0][b]
                let c10 = maps[y0 * tx + x1][b]
                let c01 = maps[y1 * tx + x0][b]
                let c11 = maps[y1 * tx + x1][b]
                let c0 = c00 * (1 - wx) + c10 * wx
                let c1 = c01 * (1 - wx) + c11 * wx
                out[y * width + x] = c0 * (1 - wy) + c1 * wy
            }
        }
        return out
    }

    /// Single-scale Retinex-style illumination normalization on luma (CPU reference).
    public static func retinex(luma: [Float], width: Int, height: Int, radius: Int = 8) -> [Float] {
        guard width > 0, height > 0, luma.count == width * height else { return luma }
        let blur = boxBlur(luma, width: width, height: height, radius: max(1, radius))
        var out = Array(repeating: Float(0), count: luma.count)
        for i in 0..<luma.count {
            let r = log(max(luma[i], 1e-4)) - log(max(blur[i], 1e-4))
            out[i] = clampf(0.5 + r * 0.35, 0, 1)
        }
        return out
    }

    /// Combined adaptive enhancement used by tests and as the CPU fallback path.
    public static func enhanceLuma(
        luma: [Float],
        width: Int,
        height: Int,
        stats: LightingStats
    ) -> [Float] {
        let params = toneParameters(for: stats)
        var work = luma
        if params.localContrast > 0.2 {
            let claheOut = clahe(luma: work, width: width, height: height, clipLimit: params.clipLimit)
            let ret = retinex(luma: work, width: width, height: height, radius: stats.mixedLighting ? 10 : 6)
            work = zip(claheOut, ret).map { a, b in
                a * params.localContrast + b * (1 - params.localContrast)
            }
        }
        return work.map { v in
            var x = v * params.gain
            x = x + params.shadowLift * (1 - x) * (1 - x)
            if x > 0.75 {
                let t = (x - 0.75) / 0.25
                x = 0.75 + (1 - params.highlightCompress) * t * 0.25
            }
            return clampf(x, 0, 1)
        }
    }

    public static func boxBlur(_ src: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var tmp = Array(repeating: Float(0), count: src.count)
        var dst = Array(repeating: Float(0), count: src.count)
        let r = radius
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                var n: Float = 0
                for k in max(0, x - r)...min(width - 1, x + r) {
                    sum += src[y * width + k]
                    n += 1
                }
                tmp[y * width + x] = sum / n
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                var n: Float = 0
                for k in max(0, y - r)...min(height - 1, y + r) {
                    sum += tmp[k * width + x]
                    n += 1
                }
                dst[y * width + x] = sum / n
            }
        }
        return dst
    }
}
