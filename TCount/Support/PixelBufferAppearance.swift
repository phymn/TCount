import Foundation
import CoreVideo
#if canImport(TCountCore)
import TCountCore
#endif

enum PixelBufferAppearance {
    static func attach(to detections: [Detection], buffer: CVPixelBuffer) -> [Detection] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)

        return detections.map { det in
            var copy = det
            copy.appearance = AppearanceHistogram.torso(
                box: det.box,
                imageWidth: width,
                imageHeight: height
            ) { x, y in
                sampleRGB(buffer: buffer, format: format, x: x, y: y)
            }
            let luma = interiorLuma(box: det.box, width: width, height: height) { x, y in
                let rgb = sampleRGB(buffer: buffer, format: format, x: x, y: y)
                return LightingMath.luma(r: rgb.0, g: rgb.1, b: rgb.2)
            }
            copy.interiorLumaMean = luma.mean
            copy.interiorLumaVariance = luma.variance
            return copy
        }
    }

    private static func interiorLuma(
        box: Box,
        width: Int,
        height: Int,
        sample: (Int, Int) -> Float
    ) -> (mean: Float, variance: Float) {
        var values: [Float] = []
        values.reserveCapacity(25)
        for row in 0..<5 {
            for col in 0..<5 {
                let x = Int(box.x + box.width * (0.2 + 0.6 * (Float(col) + 0.5) / 5))
                let y = Int(box.y + box.height * (0.2 + 0.6 * (Float(row) + 0.5) / 5))
                guard x >= 0, y >= 0, x < width, y < height else { continue }
                values.append(sample(x, y))
            }
        }
        guard !values.isEmpty else { return (0, 0) }
        let mean = values.reduce(0, +) / Float(values.count)
        var variance: Float = 0
        for value in values {
            let d = value - mean
            variance += d * d
        }
        return (mean, variance / Float(values.count))
    }

    private static func sampleRGB(
        buffer: CVPixelBuffer,
        format: OSType,
        x: Int,
        y: Int
    ) -> (Float, Float, Float) {
        if format == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) {
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let o = y * stride + x * 4
            return (Float(ptr[o + 2]) / 255, Float(ptr[o + 1]) / 255, Float(ptr[o]) / 255)
        }
        if CVPixelBufferGetPlaneCount(buffer) >= 2,
           let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
           let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let yp = yBase.assumingMemoryBound(to: UInt8.self)
            let cp = cBase.assumingMemoryBound(to: UInt8.self)
            let Y = Float(yp[y * yStride + x]) / 255
            let cIndex = (y / 2) * cStride + (x / 2) * 2
            let cb = Float(cp[cIndex]) / 255
            let cr = Float(cp[cIndex + 1]) / 255
            let rgb = ColorConversion.rgbFromYCbCr(
                y: Y, cb: cb, cr: cr,
                videoRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            )
            return (rgb.r, rgb.g, rgb.b)
        }
        return (0.5, 0.5, 0.5)
    }
}
