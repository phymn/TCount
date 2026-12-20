import Foundation

public enum WorldUnproject {
    /// Unproject a buffer pixel + LiDAR depth into ARKit world meters.
    /// Camera looks down −Z, matching ARKit.
    public static func worldPoint(
        pixelX: Float,
        pixelY: Float,
        depthMeters: Float,
        intrinsics: CameraIntrinsics,
        pose: CameraPose
    ) -> Point3 {
        let x = (pixelX - intrinsics.cx) / max(intrinsics.fx, 1) * depthMeters
        let y = (pixelY - intrinsics.cy) / max(intrinsics.fy, 1) * depthMeters
        let z = -depthMeters
        let m = pose.matrix
        let wx = m[0] * x + m[4] * y + m[8] * z + m[12]
        let wy = m[1] * x + m[5] * y + m[9] * z + m[13]
        let wz = m[2] * x + m[6] * y + m[10] * z + m[14]
        return Point3(x: wx, y: wy, z: wz)
    }
}

public enum AppearanceHistogram {
    public static let binCount = 24

    /// 8-bin histograms for R, G, and B over the upper torso.
    public static func torso(
        box: Box,
        imageWidth: Int,
        imageHeight: Int,
        rgbAt: (Int, Int) -> (Float, Float, Float)
    ) -> [Float] {
        let torso = Box(
            x: box.x + box.width * 0.2,
            y: box.y + box.height * 0.18,
            width: max(2, box.width * 0.6),
            height: max(2, box.height * 0.38)
        ).clamped(width: Float(imageWidth), height: Float(imageHeight))
        var hist = Array(repeating: Float(0), count: binCount)
        let x0 = max(0, Int(torso.x))
        let y0 = max(0, Int(torso.y))
        let x1 = min(imageWidth, Int(torso.maxX))
        let y1 = min(imageHeight, Int(torso.maxY))
        var samples: Float = 0
        let stepX = max(1, (x1 - x0) / 12)
        let stepY = max(1, (y1 - y0) / 12)
        var y = y0
        while y < y1 {
            var x = x0
            while x < x1 {
                let (r, g, b) = rgbAt(x, y)
                hist[min(7, Int(r * 8))] += 1
                hist[8 + min(7, Int(g * 8))] += 1
                hist[16 + min(7, Int(b * 8))] += 1
                samples += 1
                x += stepX
            }
            y += stepY
        }
        if samples > 0 {
            for i in 0..<binCount { hist[i] /= samples }
        }
        return hist
    }

    public static func similarity(_ a: [Float]?, _ b: [Float]?) -> Float {
        guard let a, let b, a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var na: Float = 0
        var nb: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = (na * nb).squareRoot()
        return denom > 0 ? dot / denom : 0
    }
}

public enum OverlayProjection {
    /// Map a landscape buffer box into a portrait aspect-fill viewport.
    public static func viewportRect(
        bufferBox: Box,
        bufferWidth: Float,
        bufferHeight: Float,
        viewportWidth: Float,
        viewportHeight: Float,
        orientation: ImageOrientation = .right
    ) -> Box {
        let oriented = VisionCoordinateMap.orientedSize(
            bufferWidth: bufferWidth,
            bufferHeight: bufferHeight,
            orientation: orientation
        )
        let corners = [
            Point2(x: bufferBox.x, y: bufferBox.y),
            Point2(x: bufferBox.maxX, y: bufferBox.y),
            Point2(x: bufferBox.x, y: bufferBox.maxY),
            Point2(x: bufferBox.maxX, y: bufferBox.maxY)
        ].map { bufferPointToOriented($0, bufferWidth: bufferWidth, bufferHeight: bufferHeight, orientation: orientation) }

        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 0

        let scale = max(viewportWidth / max(oriented.width, 1), viewportHeight / max(oriented.height, 1))
        let drawnW = oriented.width * scale
        let drawnH = oriented.height * scale
        let offsetX = (viewportWidth - drawnW) * 0.5
        let offsetY = (viewportHeight - drawnH) * 0.5
        return Box(
            x: offsetX + minX * scale,
            y: offsetY + minY * scale,
            width: max(1, (maxX - minX) * scale),
            height: max(1, (maxY - minY) * scale)
        )
    }

    private static func bufferPointToOriented(
        _ point: Point2,
        bufferWidth: Float,
        bufferHeight: Float,
        orientation: ImageOrientation
    ) -> Point2 {
        let u = point.x / max(bufferWidth, 1)
        let v = point.y / max(bufferHeight, 1)
        let oriented = VisionCoordinateMap.orientedSize(
            bufferWidth: bufferWidth,
            bufferHeight: bufferHeight,
            orientation: orientation
        )
        // Inverse of orientedTopLeftToRaw for a point (zero size).
        let raw = VisionCoordinateMap.orientedTopLeftToRaw(
            x: 0, y: 0, width: 0, height: 0, orientation: orientation
        )
        _ = raw
        switch orientation {
        case .up:
            return Point2(x: u * oriented.width, y: v * oriented.height)
        case .upMirrored:
            return Point2(x: (1 - u) * oriented.width, y: v * oriented.height)
        case .down:
            return Point2(x: (1 - u) * oriented.width, y: (1 - v) * oriented.height)
        case .downMirrored:
            return Point2(x: u * oriented.width, y: (1 - v) * oriented.height)
        case .right:
            // raw (u,v) -> oriented (1-v, u)
            return Point2(x: (1 - v) * oriented.width, y: u * oriented.height)
        case .rightMirrored:
            return Point2(x: v * oriented.width, y: u * oriented.height)
        case .left:
            // raw (u,v) -> oriented (v, 1-u)
            return Point2(x: v * oriented.width, y: (1 - u) * oriented.height)
        case .leftMirrored:
            return Point2(x: v * oriented.width, y: u * oriented.height)
        }
    }
}
