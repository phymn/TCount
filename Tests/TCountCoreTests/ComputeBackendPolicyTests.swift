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
        var policy = ComputeBackendPolicy(window: 5, sustainFrames: 3)
        for _ in 0..<12 {
            policy.record(latencyMs: 12, fps: 30)
        }
        XCTAssertEqual(policy.backend, .neuralEngine)
    }

    func testTransientSpikeDoesNotSwitchBackend() {
        var policy = ComputeBackendPolicy(latencyBudgetMs: 28, window: 5, sustainFrames: 3)
        for _ in 0..<5 {
            policy.record(latencyMs: 12, fps: 30)
        }
        policy.record(latencyMs: 80, fps: 30)
        for _ in 0..<5 {
            policy.record(latencyMs: 12, fps: 30)
        }
        XCTAssertEqual(policy.backend, .neuralEngine)
    }

    func testFailedFrameDoesNotSwitchBackend() {
        var policy = ComputeBackendPolicy(window: 5, sustainFrames: 2)
        for _ in 0..<5 {
            policy.record(latencyMs: 12, fps: 30)
        }
        policy.record(latencyMs: 90, fps: 8, failed: true)
        XCTAssertEqual(policy.backend, .neuralEngine)
    }

    func testFallsBackToGPUOnlyAfterSustainedSlowMedian() {
        var policy = ComputeBackendPolicy(latencyBudgetMs: 28, window: 5, sustainFrames: 3)
        for _ in 0..<5 {
            policy.record(latencyMs: 34, fps: 22)
        }
        XCTAssertEqual(policy.backend, .neuralEngine)
        policy.record(latencyMs: 34, fps: 22)
        XCTAssertEqual(policy.backend, .neuralEngine)
        policy.record(latencyMs: 36, fps: 22)
        XCTAssertEqual(policy.backend, .gpu)
        XCTAssertEqual(policy.statusLabel, "GPU")
    }

    func testGPUFallbackDoesNotPingPongBackToNeuralEngine() {
        var policy = ComputeBackendPolicy(latencyBudgetMs: 28, window: 4, sustainFrames: 2)
        for _ in 0..<6 {
            policy.record(latencyMs: 40, fps: 12)
        }
        XCTAssertEqual(policy.backend, .gpu)
        for _ in 0..<20 {
            policy.record(latencyMs: 10, fps: 30)
        }
        XCTAssertEqual(policy.backend, .gpu)
    }
}
