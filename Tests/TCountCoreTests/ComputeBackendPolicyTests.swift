import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class ComputeBackendPolicyTests: XCTestCase {
    func testStartsOnNeuralEngine() {
        let policy = ComputeBackendPolicy()
        XCTAssertEqual(policy.backend, .neuralEngine)
        XCTAssertEqual(policy.statusLabel, "ANE")
    }

    func testStaysOnNeuralEngineWhileLatencyIsInsideBudget() {
        var policy = ComputeBackendPolicy(window: 5, cooldownFrames: 2)
        for _ in 0..<8 {
            policy.record(latencyMs: 12, fps: 30)
        }
        XCTAssertEqual(policy.backend, .neuralEngine)
    }

    func testFallsBackToGPUWhenRollingLatencyExceedsBudget() {
        var policy = ComputeBackendPolicy(latencyBudgetMs: 28, window: 5, cooldownFrames: 4)
        for _ in 0..<5 {
            policy.record(latencyMs: 34, fps: 22)
        }
        XCTAssertEqual(policy.backend, .gpu)
        XCTAssertEqual(policy.statusLabel, "GPU")
    }

    func testFallsBackToGPUWhenFPSDropsBelowFloor() {
        var policy = ComputeBackendPolicy(fpsFloor: 20, window: 5, cooldownFrames: 4)
        for _ in 0..<5 {
            policy.record(latencyMs: 16, fps: 14)
        }
        XCTAssertEqual(policy.backend, .gpu)
    }

    func testInferenceFailureForcesImmediateGPUFallback() {
        var policy = ComputeBackendPolicy()
        policy.record(latencyMs: 10, fps: 30, failed: true)
        XCTAssertEqual(policy.backend, .gpu)
    }

    func testReturnsToNeuralEngineAfterCooldownWhenSpeedRecovers() {
        var policy = ComputeBackendPolicy(
            latencyBudgetMs: 28,
            fpsFloor: 20,
            window: 4,
            cooldownFrames: 3,
            recoverLatencyMs: 18,
            recoverFPS: 24
        )
        for _ in 0..<4 {
            policy.record(latencyMs: 40, fps: 12)
        }
        XCTAssertEqual(policy.backend, .gpu)
        // Cooldown still running: stay on GPU even if samples look fast.
        for _ in 0..<3 {
            policy.record(latencyMs: 10, fps: 30)
        }
        XCTAssertEqual(policy.backend, .gpu)
        for _ in 0..<4 {
            policy.record(latencyMs: 10, fps: 30)
        }
        XCTAssertEqual(policy.backend, .neuralEngine)
    }
}
