import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class HeadcountEngineTests: XCTestCase {
    func testDisplayedCountIsASingleIntegerAndRegistersImmediately() {
        let engine = HeadcountEngine()
        let people = [
            Detection(box: Box(x: 10, y: 10, width: 30, height: 80), score: 0.9),
            Detection(box: Box(x: 80, y: 12, width: 32, height: 82), score: 0.88),
            Detection(box: Box(x: 150, y: 8, width: 28, height: 78), score: 0.86)
        ]
        let snap = engine.update(
            detections: people,
            rgbWidth: 200,
            rgbHeight: 120,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        XCTAssertEqual(snap.displayedCount, 3)
        XCTAssertEqual(snap.trackerCount, 3)
        XCTAssertEqual(snap.mode, .discrete)
        XCTAssertFalse(snap.lidarUsed)
    }

    func testPlanarFalsePositiveDoesNotIncreaseCountWhenLiDAROn() {
        let engine = HeadcountEngine()
        let w = 80
        let h = 60
        let meters = Array(repeating: Float(3.5), count: w * h)
        let depth = DepthMap(width: w, height: h, meters: meters, confidence: Array(repeating: 2, count: w * h))
        let poster = Detection(box: Box(x: 40, y: 16, width: 36, height: 78), score: 0.97)
        let snap = engine.update(
            detections: [poster],
            rgbWidth: 160,
            rgbHeight: 120,
            depth: depth,
            intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120),
            lidarEnabled: true
        )
        XCTAssertEqual(snap.displayedCount, 0)
        XCTAssertGreaterThanOrEqual(snap.rejectedDetections, 1)
        XCTAssertTrue(snap.lidarUsed)
    }

    func testLiDARToggleOffIgnoresDepthAndCountsRGB() {
        let engine = HeadcountEngine()
        let depth = DepthMap(width: 8, height: 8, meters: Array(repeating: 3.5, count: 64))
        let person = Detection(box: Box(x: 10, y: 10, width: 40, height: 90), score: 0.9)
        let snap = engine.update(
            detections: [person],
            rgbWidth: 160,
            rgbHeight: 120,
            depth: depth,
            intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120),
            lidarEnabled: false
        )
        XCTAssertEqual(snap.displayedCount, 1)
        XCTAssertFalse(snap.lidarUsed)
    }

    func testResetClearsCount() {
        let engine = HeadcountEngine()
        _ = engine.update(
            detections: [Detection(box: Box(x: 4, y: 4, width: 20, height: 50), score: 0.9)],
            rgbWidth: 64,
            rgbHeight: 64,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        engine.reset()
        XCTAssertEqual(engine.lastSnapshot.displayedCount, 0)
        let empty = engine.update(
            detections: [],
            rgbWidth: 64,
            rgbHeight: 64,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        XCTAssertEqual(empty.displayedCount, 0)
    }
}
