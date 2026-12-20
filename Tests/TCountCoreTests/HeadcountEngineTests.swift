import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class HeadcountEngineTests: XCTestCase {
    private func confirm(_ engine: HeadcountEngine, detections: [Detection], frames: Int = 3) -> HeadcountSnapshot {
        var snap = HeadcountSnapshot.zero
        for _ in 0..<frames {
            snap = engine.update(
                detections: detections,
                rgbWidth: 200,
                rgbHeight: 120,
                depth: nil,
                intrinsics: nil,
                lidarEnabled: false
            )
        }
        return snap
    }

    func testUniqueCountWaitsForConfirmationThenAccumulates() {
        let engine = HeadcountEngine()
        let people = [
            Detection(box: Box(x: 10, y: 10, width: 30, height: 80), score: 0.9),
            Detection(box: Box(x: 80, y: 12, width: 32, height: 82), score: 0.88),
            Detection(box: Box(x: 150, y: 8, width: 28, height: 78), score: 0.86)
        ]
        let cautious = people.map { det -> Detection in
            var copy = det
            copy.score = 0.40
            return copy
        }
        let first = engine.update(
            detections: cautious, rgbWidth: 200, rgbHeight: 120,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        XCTAssertEqual(first.uniqueCount, 0)
        XCTAssertEqual(first.inViewCount, 0)

        let snap = confirm(engine, detections: cautious, frames: 2)
        XCTAssertEqual(snap.uniqueCount, 3)
        XCTAssertEqual(snap.inViewCount, 3)
        XCTAssertEqual(snap.displayedCount, 3)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)), [1, 2, 3])
        XCTAssertEqual(snap.mode, .discrete)
    }

    func testPlanarFalsePositiveDoesNotIncreaseCountWhenLiDAROn() {
        let engine = HeadcountEngine()
        let w = 80
        let h = 60
        let meters = Array(repeating: Float(3.5), count: w * h)
        let depth = DepthMap(width: w, height: h, meters: meters, confidence: Array(repeating: 2, count: w * h))
        let poster = Detection(box: Box(x: 40, y: 16, width: 36, height: 78), score: 0.97)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: [poster],
                rgbWidth: 160,
                rgbHeight: 120,
                depth: depth,
                intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120),
                lidarEnabled: true
            )
        }
        XCTAssertEqual(snap.uniqueCount, 0)
        XCTAssertGreaterThanOrEqual(snap.rejectedDetections, 1)
        XCTAssertTrue(snap.lidarUsed)
    }

    func testLiDARToggleOffIgnoresDepthAndCountsRGB() {
        let engine = HeadcountEngine()
        let depth = DepthMap(width: 8, height: 8, meters: Array(repeating: 3.5, count: 64))
        let person = Detection(box: Box(x: 10, y: 10, width: 40, height: 90), score: 0.9)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: [person],
                rgbWidth: 160,
                rgbHeight: 120,
                depth: depth,
                intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120),
                lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertFalse(snap.lidarUsed)
    }

    func testReentryKeepsSameUniqueIDAndResetClears() {
        let engine = HeadcountEngine()
        let appearance: [Float] = {
            var h = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
            h[1] = 0.4; h[9] = 0.3; h[18] = 0.3
            return h
        }()
        var person = Detection(box: Box(x: 20, y: 16, width: 36, height: 80), score: 0.92)
        person.appearance = appearance
        person.world = Point3(x: 0.4, y: 0.1, z: -1.8)

        _ = confirm(engine, detections: [person])
        XCTAssertEqual(engine.lastSnapshot.uniqueCount, 1)
        XCTAssertEqual(engine.lastSnapshot.overlays.first?.uniqueID, 1)

        for _ in 0..<4 {
            _ = engine.update(
                detections: [], rgbWidth: 200, rgbHeight: 120,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(engine.lastSnapshot.uniqueCount, 1)
        XCTAssertEqual(engine.lastSnapshot.inViewCount, 0)

        var returned = person
        returned.box = Box(x: 24, y: 18, width: 36, height: 80)
        let again = confirm(engine, detections: [returned])
        XCTAssertEqual(again.uniqueCount, 1)
        XCTAssertEqual(again.overlays.first?.uniqueID, 1)

        engine.reset()
        XCTAssertEqual(engine.lastSnapshot.uniqueCount, 0)
        let empty = engine.update(
            detections: [], rgbWidth: 200, rgbHeight: 120,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        XCTAssertEqual(empty.displayedCount, 0)
        XCTAssertEqual(empty.inViewCount, 0)
    }

    func testHandheldScoreAndIoUSequenceReachesUniqueCountOne() {
        let engine = HeadcountEngine()
        var box = Box(x: 30, y: 20, width: 70, height: 120)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<5 {
            snap = engine.update(
                detections: [Detection(box: box, score: 0.35)],
                rgbWidth: 240,
                rgbHeight: 180,
                depth: nil,
                intrinsics: nil,
                lidarEnabled: false
            )
            box = Box(x: box.x + 34, y: box.y + 4, width: 70, height: 120)
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(snap.inViewCount, 1)
        XCTAssertNotEqual(snap.uniqueCount, 0)
    }

    func testCloseUpPersonIsNotRejectedByScaleOrPoster() {
        let engine = HeadcountEngine()
        // Close-up side profile filling much of the frame at ~0.7 m.
        let w = 80
        let h = 60
        var meters = Array(repeating: Float(1.6), count: w * h)
        for y in 4..<56 {
            for x in 8..<72 {
                meters[y * w + x] = 0.70
            }
        }
        let depth = DepthMap(width: w, height: h, meters: meters, confidence: Array(repeating: 2, count: w * h))
        let person = Detection(box: Box(x: 16, y: 8, width: 128, height: 104), score: 0.42)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: [person],
                rgbWidth: 160,
                rgbHeight: 120,
                depth: depth,
                intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120),
                lidarEnabled: true
            )
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(snap.inViewCount, 1)
        XCTAssertEqual(snap.rejectedDetections, 0)
    }

    func testResetClearsCount() {
        let engine = HeadcountEngine()
        _ = confirm(engine, detections: [Detection(box: Box(x: 4, y: 4, width: 20, height: 50), score: 0.9)])
        engine.reset()
        XCTAssertEqual(engine.lastSnapshot.displayedCount, 0)
    }
}
