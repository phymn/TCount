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
            return copy
        }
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
