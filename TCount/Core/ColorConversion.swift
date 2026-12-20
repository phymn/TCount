import Foundation

/// CPU reference for the Metal YCbCr → RGB path used on ARKit bi-planar frames.
public enum ColorConversion {
    public struct RGB: Equatable, Sendable {
        public var r: Float
        public var g: Float
        public var b: Float
        public init(r: Float, g: Float, b: Float) {
            self.r = r
            self.g = g
            self.b = b
        }
    }

    /// Convert one YCbCr sample in 0...1 to RGB in 0...1.
    /// `videoRange` matches `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`420v`).
    /// Full range matches ARKit's usual `420YpCbCr8BiPlanarFullRange` (`420f`).
    public static func rgbFromYCbCr(y: Float, cb: Float, cr: Float, videoRange: Bool) -> RGB {
        var Y = y
        var Cb = cb
        var Cr = cr
        if videoRange {
            Y = (Y - 16 / 255) * (255 / 219)
            Cb = (Cb - 128 / 255) * (255 / 224)
            Cr = (Cr - 128 / 255) * (255 / 224)
        } else {
            Cb -= 0.5
            Cr -= 0.5
        }
        let r = Y + 1.4020 * Cr
        let g = Y - 0.344136 * Cb - 0.714136 * Cr
        let b = Y + 1.7720 * Cb
        return RGB(r: clampf(r, 0, 1), g: clampf(g, 0, 1), b: clampf(b, 0, 1))
    }

    public static func isBiPlanarYCbCr(fullRange: Bool, videoRange: Bool) -> Bool {
        fullRange || videoRange
    }
}
