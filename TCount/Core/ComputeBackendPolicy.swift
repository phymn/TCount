import Foundation

public enum ComputeBackend: String, Sendable, Equatable {
    case neuralEngine
    case gpu
}

/// Keeps Core ML on the Neural Engine until inference is genuinely slow for a sustained window.
/// A confirmed GPU fallback stays on the GPU so the backend does not ping-pong.
public struct ComputeBackendPolicy: Equatable, Sendable {
    public var latencyBudgetMs: Double
    public var window: Int
    public var sustainFrames: Int

    public private(set) var backend: ComputeBackend = .neuralEngine
    public private(set) var consecutiveSlowFrames = 0

    private var latencies: [Double] = []

    public init(
        latencyBudgetMs: Double = 28,
        window: Int = 15,
        sustainFrames: Int = 8
    ) {
        self.latencyBudgetMs = latencyBudgetMs
        self.window = window
        self.sustainFrames = sustainFrames
    }

    public var statusLabel: String {
        backend == .neuralEngine ? "ANE" : "GPU"
    }

    /// Record one valid inference sample. Failed or empty-error frames must not call this.
    @discardableResult
    public mutating func record(latencyMs: Double, fps: Double = 0, failed: Bool = false) -> ComputeBackend {
        _ = fps
        guard !failed, latencyMs.isFinite, latencyMs >= 0 else {
            return backend
        }

        latencies.append(latencyMs)
        if latencies.count > window { latencies.removeFirst(latencies.count - window) }

        guard backend == .neuralEngine, latencies.count >= window else {
            consecutiveSlowFrames = 0
            return backend
        }

        if median(latencies) > latencyBudgetMs {
            consecutiveSlowFrames += 1
        } else {
            consecutiveSlowFrames = 0
        }

        if consecutiveSlowFrames >= sustainFrames {
            backend = .gpu
            consecutiveSlowFrames = 0
        }
        return backend
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }
}
