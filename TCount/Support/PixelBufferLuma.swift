import Foundation
import CoreVideo
import Accelerate
#if canImport(TCountCore)
import TCountCore
#endif

enum PixelBufferLuma {
    /// Downsample a BGRA or YCbCr buffer into a small luma plane in 0...1 plus mean RGB.
    static func analyze(
        _ buffer: CVPixelBuffer,
        previousMeans: [Float]
    ) -> (stats: LightingStats, luma: [Float], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let srcW = CVPixelBufferGetWidth(buffer)
        let srcH = CVPixelBufferGetHeight(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let targetW = 64
        let targetH = max(1, Int((Float(srcH) / Float(max(srcW, 1))) * Float(targetW)))
        var luma = Array(repeating: Float(0), count: targetW * targetH)
        var sumR: Float = 0
        var sumG: Float = 0
        var sumB: Float = 0

        if format == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) {
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<targetH {
                let sy = min(srcH - 1, y * srcH / targetH)
                for x in 0..<targetW {
                    let sx = min(srcW - 1, x * srcW / targetW)
                    let o = sy * stride + sx * 4
                    let b = Float(ptr[o]) / 255
                    let g = Float(ptr[o + 1]) / 255
                    let r = Float(ptr[o + 2]) / 255
                    luma[y * targetW + x] = LightingMath.luma(r: r, g: g, b: b)
                    sumR += r; sumG += g; sumB += b
                }
            }
        } else if CVPixelBufferGetPlaneCount(buffer) >= 1,
                  let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let ptr = yBase.assumingMemoryBound(to: UInt8.self)
            for y in 0..<targetH {
                let sy = min(srcH - 1, y * srcH / targetH)
                for x in 0..<targetW {
                    let sx = min(srcW - 1, x * srcW / targetW)
                    let v = Float(ptr[sy * stride + sx]) / 255
                    luma[y * targetW + x] = v
                    sumR += v; sumG += v; sumB += v
                }
            }
        }

        let n = Float(max(1, luma.count))
        var meanLuma = luma.reduce(0, +) / n
        // vDSP mean as a second opinion / Accelerate path for the same plane.
        var vdspMean: Float = 0
        luma.withUnsafeBufferPointer { buf in
            if let p = buf.baseAddress {
                vDSP_meanv(p, 1, &vdspMean, vDSP_Length(luma.count))
            }
        }
        if vdspMean.isFinite { meanLuma = vdspMean }

        let stats = LightingMath.analyze(
            luma: luma,
            width: targetW,
            height: targetH,
            meanRGB: (sumR / n, sumG / n, sumB / n),
            previousMeans: previousMeans
        )
        _ = meanLuma
        return (stats, luma, targetW, targetH)
    }
}
