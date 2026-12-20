import Foundation

public enum ComputeBackend: String, Sendable, Equatable {
    case neuralEngine
    case gpu
}

/// Keeps Core ML on the Neural Engine until inference is too slow, then offloads to the GPU.
public struct ComputeBackendPolicy: Equatable, Sendable {
    public var latencyBudgetMs: Double
    public var fpsFloor: Double
    public var window: Int
    public var cooldownFrames: Int
    public var recoverLatencyMs: Double
    public var recoverFPS: Double

    public private(set) var backend: ComputeBackend = .neuralEngine
    public private(set) var cooldownRemaining = 0

    private var latencies: [Double] = []
    private var fpsSamples: [Double] = []

    public init(
        latencyBudgetMs: Double = 28,
        fpsFloor: Double = 20,
        window: Int = 15,
        cooldownFrames: Int = 30,
        recoverLatencyMs: Double = 18,
        recoverFPS: Double = 24
    ) {
        self.latencyBudgetMs = latencyBudgetMs
        self.fpsFloor = fpsFloor
        self.window = window
        self.cooldownFrames = cooldownFrames
        self.recoverLatencyMs = recoverLatencyMs
        self.recoverFPS = recoverFPS
    }

    public var statusLabel: String {
        backend == .neuralEngine ? "ANE" : "GPU"
    }

    /// Record one inference sample. `failed` forces an immediate GPU fallback.
    @discardableResult
    public mutating func record(latencyMs: Double, fps: Double, failed: Bool = false) -> ComputeBackend {
        let coolingDown = cooldownRemaining > 0
        if coolingDown { cooldownRemaining -= 1 }

        latencies.append(latencyMs)
        fpsSamples.append(fps)
        if latencies.count > window { latencies.removeFirst(latencies.count - window) }
        if fpsSamples.count > window { fpsSamples.removeFirst(fpsSamples.count - window) }

        let avgLatency = latencies.reduce(0, +) / Double(max(latencies.count, 1))
        let avgFPS = fpsSamples.reduce(0, +) / Double(max(fpsSamples.count, 1))
        let windowFull = latencies.count >= window

        if backend == .neuralEngine {
            let tooSlow = windowFull && (avgLatency > latencyBudgetMs || avgFPS < fpsFloor)
            if failed || tooSlow {
                backend = .gpu
                cooldownRemaining = cooldownFrames
            }
        } else if !coolingDown, windowFull, avgLatency <= recoverLatencyMs, avgFPS >= recoverFPS, !failed {
            backend = .neuralEngine
            cooldownRemaining = cooldownFrames
        }
        return backend
    }
}
