import Foundation

/// Affine map from normalized camera-image coordinates to normalized viewport coordinates.
public struct NormalizedDisplayTransform: Equatable, Sendable {
    public var a: Float
    public var b: Float
    public var c: Float
    public var d: Float
    public var tx: Float
    public var ty: Float

    public init(a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public func apply(x: Float, y: Float) -> Point2 {
        Point2(x: a * x + c * y + tx, y: b * x + d * y + ty)
    }
}

public enum DisplayProjection {
    /// Portrait display transform for a landscape ARKit buffer, matching aspect-fill preview.
    /// Image coordinates are normalized with origin at the top-left of the raw buffer.
    public static func portraitAspectFill(
        imageWidth: Float,
        imageHeight: Float,
        viewportWidth: Float,
        viewportHeight: Float
    ) -> NormalizedDisplayTransform {
        // Rotate the landscape buffer 90° clockwise into portrait, then aspect-fill the viewport.
        let orientedW = imageHeight
        let orientedH = imageWidth
        let scale = max(viewportWidth / max(orientedW, 1), viewportHeight / max(orientedH, 1))
        let drawnW = orientedW * scale
        let drawnH = orientedH * scale
        let offsetX = (viewportWidth - drawnW) * 0.5
        let offsetY = (viewportHeight - drawnH) * 0.5
        // raw (u, v) -> oriented (1 - v, u), then to viewport pixels, then back to normalized viewport.
        // viewX = offsetX + (1 - v) * drawnW
        // viewY = offsetY + u * drawnH
        return NormalizedDisplayTransform(
            a: 0,
            b: drawnH / max(viewportHeight, 1),
            c: -drawnW / max(viewportWidth, 1),
            d: 0,
            tx: (offsetX + drawnW) / max(viewportWidth, 1),
            ty: offsetY / max(viewportHeight, 1)
        )
    }

    public static func viewportRect(
        bufferBox: Box,
        bufferWidth: Float,
        bufferHeight: Float,
        viewportWidth: Float,
        viewportHeight: Float,
        transform: NormalizedDisplayTransform
    ) -> Box {
        let corners = [
            (bufferBox.x / max(bufferWidth, 1), bufferBox.y / max(bufferHeight, 1)),
            (bufferBox.maxX / max(bufferWidth, 1), bufferBox.y / max(bufferHeight, 1)),
            (bufferBox.x / max(bufferWidth, 1), bufferBox.maxY / max(bufferHeight, 1)),
            (bufferBox.maxX / max(bufferWidth, 1), bufferBox.maxY / max(bufferHeight, 1))
        ].map { transform.apply(x: $0.0, y: $0.1) }
        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 0
        return Box(
            x: minX * viewportWidth,
            y: minY * viewportHeight,
            width: max(1, (maxX - minX) * viewportWidth),
            height: max(1, (maxY - minY) * viewportHeight)
        )
    }
}

/// End-to-end box mapping used by tests: model canvas → oriented image → buffer → viewport.
public enum PersonBoxPipeline {
    public static func bufferBox(
        modelCenterX: Float,
        modelCenterY: Float,
        modelWidth: Float,
        modelHeight: Float,
        bufferWidth: Float,
        bufferHeight: Float,
        orientation: ImageOrientation
    ) -> Box {
        let oriented = VisionCoordinateMap.orientedSize(
            bufferWidth: bufferWidth,
            bufferHeight: bufferHeight,
            orientation: orientation
        )
        let fitted = LetterboxMap.unmap(
            modelX: modelCenterX - modelWidth * 0.5,
            modelY: modelCenterY - modelHeight * 0.5,
            modelWidth: modelWidth,
            modelHeight: modelHeight,
            orientedWidth: oriented.width,
            orientedHeight: oriented.height
        )
        return VisionCoordinateMap.bufferBox(
            visionX: fitted.x,
            visionY: 1 - fitted.y - fitted.height,
            visionWidth: fitted.width,
            visionHeight: fitted.height,
            orientation: orientation,
            bufferWidth: bufferWidth,
            bufferHeight: bufferHeight
        )
    }
}
