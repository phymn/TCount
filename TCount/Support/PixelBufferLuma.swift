import Foundation
import CoreVideo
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
        // Coarse stride keeps lighting stats off the full 1920×1440 walk.
        let step = 24
        let targetW = max(1, (srcW + step - 1) / step)
        let targetH = max(1, (srcH + step - 1) / step)
        var luma = Array(repeating: Float(0), count: targetW * targetH)
        var sumR: Float = 0
        var sumG: Float = 0
        var sumB: Float = 0

        if format == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<targetH {
                let sy = min(srcH - 1, y * step)
                for x in 0..<targetW {
                    let sx = min(srcW - 1, x * step)
                    let o = sy * rowBytes + sx * 4
                    let b = Float(ptr[o]) / 255
                    let g = Float(ptr[o + 1]) / 255
                    let r = Float(ptr[o + 2]) / 255
                    luma[y * targetW + x] = LightingMath.luma(r: r, g: g, b: b)
                    sumR += r; sumG += g; sumB += b
                }
            }
        } else if CVPixelBufferGetPlaneCount(buffer) >= 1,
                  let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let ptr = yBase.assumingMemoryBound(to: UInt8.self)
            for y in 0..<targetH {
                let sy = min(srcH - 1, y * step)
                for x in 0..<targetW {
                    let sx = min(srcW - 1, x * step)
                    let v = Float(ptr[sy * rowBytes + sx]) / 255
                    luma[y * targetW + x] = v
                    sumR += v; sumG += v; sumB += v
                }
            }
        }

        let n = Float(max(1, luma.count))
        let stats = LightingMath.analyze(
            luma: luma,
            width: targetW,
            height: targetH,
            meanRGB: (sumR / n, sumG / n, sumB / n),
            previousMeans: previousMeans
        )
        return (stats, luma, targetW, targetH)
    }
}
