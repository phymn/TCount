import Foundation

/// Velocity-adaptive box smoother. Stationary boxes stay steady; movers stay responsive.
public struct AdaptiveBoxSmoother: Equatable, Sendable {
    public private(set) var box: Box?

    public init() {}

    public mutating func reset(_ box: Box) {
        self.box = box
    }

    public mutating func update(_ measured: Box, speed: Float) -> Box {
        guard let previous = box else {
            box = measured
            return measured
        }
        let moving = speed > max(3.0, 0.08 * max(measured.height, previous.height))
        let alpha: Float = moving ? 0.75 : 0.28
        let next = Box(
            x: alpha * measured.x + (1 - alpha) * previous.x,
            y: alpha * measured.y + (1 - alpha) * previous.y,
            width: alpha * measured.width + (1 - alpha) * previous.width,
            height: alpha * measured.height + (1 - alpha) * previous.height
        )
        box = next
        return next
    }
}
