import Foundation

/// Matches `CGImagePropertyOrientation` raw values so the mapper stays testable off-device.
public enum ImageOrientation: UInt32, Sendable, Equatable {
    case up = 1
    case upMirrored = 2
    case down = 3
    case downMirrored = 4
    case leftMirrored = 5
    case right = 6
    case rightMirrored = 7
    case left = 8
}

/// Maps Vision boxes from the oriented image back into the raw camera buffer.
public enum VisionCoordinateMap {
    /// Vision returns normalized boxes in the **oriented** image, origin bottom-left.
    /// ARKit `capturedImage` and the depth map stay in the raw buffer's landscape,
    /// top-left pixel space. This converts one space into the other.
    public static func bufferBox(
        visionX: Float,
        visionY: Float,
        visionWidth: Float,
        visionHeight: Float,
        orientation: ImageOrientation,
        bufferWidth: Float,
        bufferHeight: Float
    ) -> Box {
        // Oriented top-left normalized rect.
        let ux = visionX
        let uy = 1 - visionY - visionHeight
        let uw = visionWidth
        let uh = visionHeight

        let raw = orientedTopLeftToRaw(
            x: ux, y: uy, width: uw, height: uh,
            orientation: orientation
        )
        return Box(
            x: raw.x * bufferWidth,
            y: raw.y * bufferHeight,
            width: raw.width * bufferWidth,
            height: raw.height * bufferHeight
        ).clamped(width: bufferWidth, height: bufferHeight)
    }

    /// Oriented size after applying `orientation` to a raw buffer.
    public static func orientedSize(
        bufferWidth: Float,
        bufferHeight: Float,
        orientation: ImageOrientation
    ) -> (width: Float, height: Float) {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return (bufferHeight, bufferWidth)
        case .up, .upMirrored, .down, .downMirrored:
            return (bufferWidth, bufferHeight)
        }
    }

    /// Convert an oriented top-left normalized rect into a raw-buffer top-left normalized rect.
    public static func orientedTopLeftToRaw(
        x: Float,
        y: Float,
        width: Float,
        height: Float,
        orientation: ImageOrientation
    ) -> (x: Float, y: Float, width: Float, height: Float) {
        switch orientation {
        case .up:
            return (x, y, width, height)
        case .upMirrored:
            return (1 - x - width, y, width, height)
        case .down:
            return (1 - x - width, 1 - y - height, width, height)
        case .downMirrored:
            return (x, 1 - y - height, width, height)
        case .right:
            // 90° CW to upright: raw (u,v) -> oriented (1-v, u)
            // inverse: rawU = orientedV, rawV = 1 - orientedU - orientedW
            return (y, 1 - x - width, height, width)
        case .rightMirrored:
            // 90° CW then horizontal mirror.
            return (1 - y - height, 1 - x - width, height, width)
        case .left:
            // 90° CCW to upright: raw (u,v) -> oriented (v, 1-u)
            // inverse: rawU = 1 - orientedV - orientedH, rawV = orientedU
            return (1 - y - height, x, height, width)
        case .leftMirrored:
            return (y, x, height, width)
        }
    }
}
