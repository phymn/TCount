import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

/// Xcode test target: same core contracts as the Linux `swift test` suite.
final class TCountCoreBridgeTests: XCTestCase {
    func testImmediateHeadcountInteger() {
        let engine = HeadcountEngine()
        let snap = engine.update(
            detections: [
                Detection(box: Box(x: 8, y: 8, width: 24, height: 70), score: 0.9),
                Detection(box: Box(x: 50, y: 10, width: 24, height: 70), score: 0.9)
            ],
            rgbWidth: 100,
            rgbHeight: 100,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        var confirmed = snap
        for _ in 0..<2 {
            confirmed = engine.update(
                detections: [
                    Detection(box: Box(x: 8, y: 8, width: 24, height: 70), score: 0.9),
                    Detection(box: Box(x: 50, y: 10, width: 24, height: 70), score: 0.9)
                ],
                rgbWidth: 100,
                rgbHeight: 100,
                depth: nil,
                intrinsics: nil,
                lidarEnabled: false
            )
        }
        XCTAssertEqual(confirmed.uniqueCount, 2)
    }

    func testLightingMixedAndTone() {
        var luma = Array(repeating: Float(0.05), count: 64)
        for i in 32..<64 { luma[i] = 0.96 }
        let stats = LightingMath.analyze(luma: luma, width: 8, height: 8)
        XCTAssertTrue(stats.mixedLighting)
        let tone = LightingMath.toneParameters(for: stats)
        XCTAssertGreaterThan(tone.localContrast, 0.5)
    }

    func testDepthRejectsFlushPoster() {
        let meters = Array(repeating: Float(3.4), count: 40 * 30)
        let depth = DepthMap(width: 40, height: 30, meters: meters, confidence: Array(repeating: 2, count: 1200))
        let fused = DepthFusion.fuse(
            detections: [Detection(box: Box(x: 20, y: 10, width: 30, height: 60), score: 0.95)],
            rgbWidth: 80,
            rgbHeight: 60,
            depth: depth,
            intrinsics: CameraIntrinsics(fx: 70, fy: 70, cx: 40, cy: 30, imageWidth: 80, imageHeight: 60)
        )
        XCTAssertEqual(fused.first?.rejectedReason, "planar-background")
    }
}
