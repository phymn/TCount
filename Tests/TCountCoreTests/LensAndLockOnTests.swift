import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class LensAndLockOnTests: XCTestCase {
    func testHighConfidenceFrontPersonConfirmsOnSecondConsecutiveFrame() {
        let engine = HeadcountEngine()
        let person = Detection(box: Box(x: 40, y: 20, width: 80, height: 140), score: 0.82)
        let first = engine.update(
            detections: [person],
            rgbWidth: 320,
            rgbHeight: 240,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        XCTAssertEqual(first.uniqueCount, 0)
        let snap = engine.update(
            detections: [person],
            rgbWidth: 320,
            rgbHeight: 240,
            depth: nil,
            intrinsics: nil,
            lidarEnabled: false
        )
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(snap.inViewCount, 1)
        XCTAssertEqual(snap.overlays.first?.uniqueID, 1)
    }

    func testLowConfidenceFlickerNeedsThreeOfFiveFrames() {
        let tracker = SpatialDepthTracker()
        let det = Detection(box: Box(x: 10, y: 10, width: 40, height: 80), score: 0.40)
        _ = tracker.update(detections: [det], frameWidth: 320, frameHeight: 240)
        XCTAssertEqual(tracker.visibleCount, 0)
        _ = tracker.update(detections: [det], frameWidth: 320, frameHeight: 240)
        XCTAssertEqual(tracker.visibleCount, 0)
        _ = tracker.update(detections: [det], frameWidth: 320, frameHeight: 240)
        XCTAssertEqual(tracker.visibleCount, 1)
    }

    func testAutoLensZoomsInForDistantPeopleAndReturnsWhenClose() {
        let lens = AutoLensController(supportedZooms: [0.5, 1, 2, 5], lidarAvailable: true)
        var t: TimeInterval = 0
        var decision = lens.decision()
        // One genuinely distant person for 3 s.
        for _ in 0..<7 {
            t += 0.5
            decision = lens.update(hint: LensHint(
                personCount: 1,
                smallestHeightFraction: 0.08,
                largestHeightFraction: 0.08,
                medianDepthMeters: 6.2,
                timestamp: t
            ))
        }
        XCTAssertEqual(decision.uiZoom, 2, accuracy: 0.01)
        XCTAssertFalse(decision.useARKit)

        // A closer person returns to 1× LiDAR promptly.
        for _ in 0..<3 {
            t += 0.5
            decision = lens.update(hint: LensHint(
                personCount: 1,
                smallestHeightFraction: 0.55,
                largestHeightFraction: 0.55,
                medianDepthMeters: 1.6,
                timestamp: t
            ))
        }
        XCTAssertEqual(decision.uiZoom, 1, accuracy: 0.01)
        XCTAssertTrue(decision.useARKit)
    }

    func testAutoLensCooldownPreventsRapidOscillation() {
        let lens = AutoLensController(supportedZooms: [1, 2, 5], lidarAvailable: true)
        var t: TimeInterval = 0
        for _ in 0..<7 {
            t += 0.5
            _ = lens.update(hint: LensHint(
                personCount: 1, smallestHeightFraction: 0.08, largestHeightFraction: 0.08,
                medianDepthMeters: 6, timestamp: t
            ))
        }
        let zoomed = lens.currentZoom
        XCTAssertGreaterThan(zoomed, 1.5)
        // Immediate close hint must not snap back during cooldown.
        t += 0.2
        let held = lens.update(hint: LensHint(
            personCount: 1, smallestHeightFraction: 0.6, largestHeightFraction: 0.6,
            medianDepthMeters: 1.2, timestamp: t
        ))
        XCTAssertEqual(held.uiZoom, zoomed, accuracy: 0.01)
    }

    func testManualZoomOverridesAutoUntilOneX() {
        let lens = AutoLensController(supportedZooms: [0.5, 1, 2, 5], lidarAvailable: true)
        lens.setManualZoom(5)
        let manual = lens.update(hint: LensHint(
            personCount: 1, smallestHeightFraction: 0.5, largestHeightFraction: 0.5,
            medianDepthMeters: 1.5, timestamp: 10
        ))
        XCTAssertEqual(manual.uiZoom, 5, accuracy: 0.01)
        XCTAssertFalse(manual.autoActive)
        lens.setAutoEnabled(true)
        XCTAssertTrue(lens.decision().autoActive)
    }

    func testUniqueCountSurvivesLensSwitchWithoutReset() {
        let engine = HeadcountEngine()
        var person = Detection(box: Box(x: 30, y: 20, width: 70, height: 120), score: 0.88)
        person.appearance = {
            var h = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
            h[2] = 0.5; h[10] = 0.3; h[20] = 0.2
            return h
        }()
        _ = engine.update(
            detections: [person], rgbWidth: 320, rgbHeight: 240,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        let first = engine.update(
            detections: [person], rgbWidth: 320, rgbHeight: 240,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        XCTAssertEqual(first.uniqueCount, 1)
        let id = first.overlays.first?.uniqueID

        // Simulate a lens switch: same person, shifted box, engine is not reset.
        person.box = Box(x: 48, y: 28, width: 90, height: 150)
        let after = engine.update(
            detections: [person], rgbWidth: 320, rgbHeight: 240,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        XCTAssertEqual(after.uniqueCount, 1)
        XCTAssertEqual(after.overlays.first?.uniqueID, id)
    }

    func testDetectionScaleMapsBoxesBackToFullBuffer() {
        let small = Detection(box: Box(x: 64, y: 48, width: 32, height: 40), score: 0.7)
        let mapped = DetectionScale.mapToFullBuffer(
            [small], fromWidth: 640, fromHeight: 480, toWidth: 1920, toHeight: 1440
        )
        XCTAssertEqual(mapped[0].box.x, 192, accuracy: 0.1)
        XCTAssertEqual(mapped[0].box.y, 144, accuracy: 0.1)
        XCTAssertEqual(mapped[0].box.width, 96, accuracy: 0.1)
        let size = DetectionScale.detectionSize(fullWidth: 1920, fullHeight: 1440, maxSide: 640)
        XCTAssertEqual(size.width, 640)
        XCTAssertEqual(size.height, 480)
    }
}
