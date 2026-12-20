import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class TrackerTests: XCTestCase {
    func testOneFrameFlickerIsNotConfirmed() {
        let tracker = SpatialDepthTracker()
        let det = Detection(box: Box(x: 40, y: 20, width: 50, height: 120), score: 0.91)
        let tracks = tracker.update(detections: [det])
        XCTAssertEqual(tracker.visibleCount, 0)
        XCTAssertEqual(tracks.first?.hits, 1)
        XCTAssertFalse(tracks.first?.confirmed ?? true)
    }

    func testTwoConsecutiveSolidFramesConfirmTrack() {
        let tracker = SpatialDepthTracker()
        let det = Detection(box: Box(x: 40, y: 20, width: 50, height: 120), score: 0.91)
        _ = tracker.update(detections: [det])
        XCTAssertEqual(tracker.visibleCount, 0)
        let tracks = tracker.update(detections: [det])
        XCTAssertEqual(tracker.visibleCount, 1)
        XCTAssertTrue(tracks.first?.confirmed ?? false)
    }

    func testLostTrackKeepsItsIDAcrossAShortGap() {
        let tracker = SpatialDepthTracker()
        let det = Detection(box: Box(x: 40, y: 20, width: 50, height: 120), score: 0.91)
        _ = tracker.update(detections: [det])
        _ = tracker.update(detections: [det])
        let id = tracker.snapshot().first?.id
        for _ in 0..<20 {
            _ = tracker.update(detections: [])
        }
        XCTAssertEqual(tracker.snapshot().first?.id, id)
        XCTAssertFalse(tracker.snapshot().first?.isVisible ?? true)
        _ = tracker.update(detections: [det])
        _ = tracker.update(detections: [det])
        XCTAssertEqual(tracker.snapshot().first?.id, id)
        XCTAssertEqual(tracker.visibleCount, 1)
    }

    func testHandheldMotionWithModestScoreAndIoUStillConfirms() {
        let tracker = SpatialDepthTracker()
        // score 0.35 and IoU ~0.35 between frames used to fail score-weighted matching,
        // so minHits never accumulated and the live count stayed at 0.
        var box = Box(x: 40, y: 30, width: 80, height: 140)
        for step in 0..<5 {
            let det = Detection(box: box, score: 0.35)
            _ = tracker.update(detections: [det])
            // Shift enough that consecutive IoU stays near 0.35.
            box = Box(x: box.x + 38, y: box.y + 4, width: 80, height: 140)
            _ = step
        }
        XCTAssertEqual(tracker.visibleCount, 1)
        XCTAssertEqual(tracker.snapshot().filter(\.confirmed).count, 1)
    }

    func testTwoPeopleStayDistinctWhenSeparated() {
        let tracker = SpatialDepthTracker()
        let a = Detection(box: Box(x: 10, y: 10, width: 40, height: 100), score: 0.9, depthMeters: 1.6)
        let b = Detection(box: Box(x: 120, y: 12, width: 42, height: 104), score: 0.88, depthMeters: 2.4)
        _ = tracker.update(detections: [a, b])
        _ = tracker.update(detections: [a, b])
        _ = tracker.update(detections: [a, b])
        XCTAssertEqual(tracker.visibleCount, 2)
        let movedA = Detection(box: Box(x: 14, y: 12, width: 40, height: 100), score: 0.9, depthMeters: 1.62)
        let movedB = Detection(box: Box(x: 118, y: 10, width: 42, height: 104), score: 0.87, depthMeters: 2.38)
        let tracks = tracker.update(detections: [movedA, movedB])
        XCTAssertEqual(tracks.filter(\.confirmed).count, 2)
        XCTAssertEqual(Set(tracks.map(\.id)).count, 2)
    }

    func testDepthGatePreventsMatchingPeopleAtDifferentRanges() {
        let tracker = SpatialDepthTracker()
        let near = Detection(box: Box(x: 50, y: 40, width: 60, height: 140), score: 0.93, depthMeters: 1.4)
        _ = tracker.update(detections: [near])
        _ = tracker.update(detections: [near])
        _ = tracker.update(detections: [near])
        let farSamePixels = Detection(box: Box(x: 52, y: 42, width: 60, height: 140), score: 0.92, depthMeters: 3.6)
        let tracks = tracker.update(detections: [farSamePixels])
        XCTAssertEqual(tracks.filter(\.isVisible).count, 1)
        XCTAssertEqual(tracks.count, 2, "A far person in the same pixels should start a new track, not steal the near ID")
    }

    func testLowScoreDetectionKeepsOccludedTrackAlive() {
        let tracker = SpatialDepthTracker()
        let strong = Detection(box: Box(x: 30, y: 30, width: 48, height: 130), score: 0.9)
        _ = tracker.update(detections: [strong])
        _ = tracker.update(detections: [strong])
        _ = tracker.update(detections: [strong])
        let weak = Detection(box: Box(x: 32, y: 31, width: 48, height: 130), score: 0.22)
        let tracks = tracker.update(detections: [weak])
        XCTAssertEqual(tracks.filter(\.confirmed).count, 1)
        XCTAssertEqual(tracks.first?.id, 1)
    }

    func testRejectedPlanarDetectionIsNotRegistered() {
        let tracker = SpatialDepthTracker()
        var poster = Detection(box: Box(x: 20, y: 20, width: 80, height: 160), score: 0.95)
        poster.isPlanar = true
        poster.rejectedReason = "planar-background"
        _ = tracker.update(detections: [poster])
        XCTAssertEqual(tracker.visibleCount, 0)
    }

    func testHungarianPrefersLowerCostPairs() {
        let cost: [[Float]] = [
            [0.1, 0.9],
            [0.8, 0.2]
        ]
        let pairs = HungarianAssigner.assign(cost: cost, maxCost: 0.85)
        XCTAssertEqual(pairs.count, 2)
        XCTAssertTrue(pairs.contains { $0.0 == 0 && $0.1 == 0 })
        XCTAssertTrue(pairs.contains { $0.0 == 1 && $0.1 == 1 })
    }

    func testKalmanPredictsTowardMotion() {
        var kf = KalmanBoxFilter(box: Box(x: 0, y: 0, width: 20, height: 40))
        kf.update(box: Box(x: 0, y: 0, width: 20, height: 40))
        kf.predict()
        kf.update(box: Box(x: 10, y: 0, width: 20, height: 40))
        kf.predict()
        XCTAssertGreaterThan(kf.box.midX, 10)
    }
}
