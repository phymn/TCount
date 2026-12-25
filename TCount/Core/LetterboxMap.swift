import Foundation

/// Undoes Vision `.scaleFit` letterboxing so model-square boxes land on the oriented image.
public enum LetterboxMap {
    public struct Fit: Equatable, Sendable {
        public var scale: Float
        public var padX: Float
        public var padY: Float
        public var contentWidth: Float
        public var contentHeight: Float
        public var modelSide: Float
    }

    public static func fit(orientedWidth: Float, orientedHeight: Float, modelSide: Float = 640) -> Fit {
        let scale = min(modelSide / max(orientedWidth, 1), modelSide / max(orientedHeight, 1))
        let contentWidth = orientedWidth * scale
        let contentHeight = orientedHeight * scale
        return Fit(
            scale: scale,
            padX: (modelSide - contentWidth) * 0.5,
            padY: (modelSide - contentHeight) * 0.5,
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            modelSide: modelSide
        )
    }

    /// `modelBox` is normalized top-left in the square model canvas.
    /// Returns a normalized top-left box in the oriented image.
    public static func unmap(
        modelX: Float,
        modelY: Float,
        modelWidth: Float,
        modelHeight: Float,
        orientedWidth: Float,
        orientedHeight: Float,
        modelSide: Float = 640
    ) -> (x: Float, y: Float, width: Float, height: Float) {
        let fit = fit(orientedWidth: orientedWidth, orientedHeight: orientedHeight, modelSide: modelSide)
        let x = (modelX * fit.modelSide - fit.padX) / max(fit.contentWidth, 1)
        let y = (modelY * fit.modelSide - fit.padY) / max(fit.contentHeight, 1)
        let w = (modelWidth * fit.modelSide) / max(fit.contentWidth, 1)
        let h = (modelHeight * fit.modelSide) / max(fit.contentHeight, 1)
        return (x, y, w, h)
    }
}
