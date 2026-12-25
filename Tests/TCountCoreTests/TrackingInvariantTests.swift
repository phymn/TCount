import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class TrackingInvariantTests: XCTestCase {
    func testInViewNeverExceedsTotalAndOverlaysAlwaysHaveIDs() {
        let engine = HeadcountEngine()
        let person = Detection(box: Box(x: 20, y: 16, width: 40, height: 90), score: 0.82)
        var snap = engine.update(
            detections: [person], rgbWidth: 200, rgbHeight: 160,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        XCTAssertTrue(snap.overlays.allSatisfy { $0.uniqueID > 0 })
        XCTAssertEqual(snap.overlays.count, snap.inViewCount)

        for _ in 0..<2 {
            snap = engine.update(
                detections: [person], rgbWidth: 200, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        XCTAssertTrue(snap.overlays.allSatisfy { $0.uniqueID > 0 })

        for _ in 0..<3 {
            snap = engine.update(
                detections: [], rgbWidth: 200, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        XCTAssertTrue(snap.overlays.isEmpty)
    }

    func testSceneCutDoesNotReuseOldID() {
        let engine = HeadcountEngine()
        let appearance = histogram(bin: 2)
        var people: [Detection] = []
        for i in 0..<4 {
            var det = Detection(box: Box(x: Float(10 + i * 40), y: 20, width: 28, height: 80), score: 0.9)
            det.appearance = appearance
            people.append(det)
        }
        var snap = HeadcountSnapshot.zero
        for _ in 0..<2 {
            snap = engine.update(
                detections: people, rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        let oldIDs = Set(snap.overlays.map(\.uniqueID))

        for _ in 0..<3 {
            _ = engine.update(
                detections: [], rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        var replacement = Detection(box: Box(x: 12, y: 22, width: 28, height: 80), score: 0.92)
        replacement.appearance = appearance
        for _ in 0..<2 {
            snap = engine.update(
                detections: [replacement], rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.overlays.count, 1)
        XCTAssertFalse(oldIDs.contains(snap.overlays[0].uniqueID))
        XCTAssertGreaterThan(snap.uniqueCount, 4)
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
    }

    func testDifferentAppearanceAtSameSpotGetsANewID() {
        let ledger = UniquePersonLedger()
        ledger.beginFrame()
        let first = ledger.register(
            box: Box(x: 40, y: 30, width: 50, height: 120),
            world: nil,
            appearance: histogram(bin: 1),
            existingID: nil
        )
        ledger.beginFrame()
        let second = ledger.register(
            box: Box(x: 41, y: 31, width: 50, height: 118),
            world: nil,
            appearance: histogram(bin: 18),
            existingID: nil
        )
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(ledger.uniqueCount, 2)
    }

    func testStackedBoxesOnOnePersonMergeToOne() {
        var a = Detection(box: Box(x: 30, y: 20, width: 50, height: 120), score: 0.91)
        a.source = .coreML
        var b = Detection(box: Box(x: 36, y: 28, width: 46, height: 110), score: 0.84)
        b.source = .coreML
        var c = Detection(box: Box(x: 34, y: 24, width: 42, height: 70), score: 0.80)
        c.source = .coreML
        let merged = DepthFusion.mergeOverlappingPeople([a, b, c])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].score, 0.91, accuracy: 0.001)
    }

    func testDensityEstimatorIsThrottledInACrowd() {
        let engine = HeadcountEngine()
        let meters = Array(repeating: Float(2.4), count: 80 * 60)
        let depth = DepthMap(width: 80, height: 60, meters: meters, confidence: Array(repeating: 2, count: 80 * 60))
        let intrinsics = CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120)
        var people: [Detection] = []
        for i in 0..<8 {
            var det = Detection(box: Box(x: Float(4 + (i % 4) * 38), y: Float(8 + (i / 4) * 52), width: 24, height: 44), score: 0.9)
            det.source = .coreML
            people.append(det)
        }
        for _ in 0..<6 {
            _ = engine.update(
                detections: people, rgbWidth: 160, rgbHeight: 120,
                depth: depth, intrinsics: intrinsics, lidarEnabled: true
            )
        }
        XCTAssertEqual(engine.densityEstimateRuns, 2)
        XCTAssertLessThanOrEqual(engine.lastSnapshot.inViewCount, engine.lastSnapshot.uniqueCount)
    }

    func testOverlaysNeverShareAnIDInTheSameFrame() {
        let engine = HeadcountEngine()
        var people: [Detection] = []
        for i in 0..<5 {
            var det = Detection(box: Box(x: Float(8 + i * 36), y: 18, width: 28, height: 84), score: 0.9)
            det.appearance = histogram(bin: i)
            people.append(det)
        }
        for frame in 0..<12 {
            let jitter = Float(frame % 3) - 1
            let moved = people.enumerated().map { index, det -> Detection in
                var copy = det
                copy.box = Box(x: det.box.x + jitter, y: det.box.y + jitter * 0.5, width: det.box.width, height: det.box.height)
                copy.appearance = histogram(bin: index)
                return copy
            }
            let snap = engine.update(
                detections: moved, rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            let ids = snap.overlays.map(\.uniqueID)
            XCTAssertEqual(Set(ids).count, ids.count, "frame \(frame) emitted duplicate IDs \(ids)")
            XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        }
    }

    func testLedgerRefusesTheSameIDTwiceInOneFrame() {
        let ledger = UniquePersonLedger()
        ledger.beginFrame()
        let first = ledger.register(
            box: Box(x: 10, y: 10, width: 40, height: 90),
            world: nil,
            appearance: histogram(bin: 2),
            existingID: nil
        )
        ledger.beginFrame()
        let claimed = ledger.register(
            box: Box(x: 12, y: 11, width: 40, height: 90),
            world: nil,
            appearance: histogram(bin: 2),
            existingID: first
        )
        let second = ledger.register(
            box: Box(x: 80, y: 12, width: 40, height: 90),
            world: nil,
            appearance: histogram(bin: 9),
            existingID: first
        )
        XCTAssertEqual(claimed, first)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(ledger.uniqueCount, 2)
    }

    func testIDsStayMonotonicAfterMoreThanOneHundredPeople() {
        let engine = HeadcountEngine()
        var highest = 0
        for i in 0..<101 {
            let x: Float = (i % 2 == 0) ? 16 : 120
            var person = Detection(box: Box(x: x, y: 16, width: 36, height: 90), score: 0.93)
            person.appearance = histogram(bin: i % AppearanceHistogram.binCount)
            var snap = HeadcountSnapshot.zero
            for _ in 0..<2 {
                snap = engine.update(
                    detections: [person], rgbWidth: 200, rgbHeight: 160,
                    depth: nil, intrinsics: nil, lidarEnabled: false
                )
            }
            XCTAssertEqual(snap.overlays.count, 1)
            let id = snap.overlays[0].uniqueID
            XCTAssertGreaterThan(id, highest)
            highest = id
            for _ in 0..<32 {
                _ = engine.update(
                    detections: [], rgbWidth: 200, rgbHeight: 160,
                    depth: nil, intrinsics: nil, lidarEnabled: false
                )
            }
        }
        XCTAssertGreaterThan(engine.lastSnapshot.uniqueCount, 100)
        var next = Detection(box: Box(x: 90, y: 18, width: 36, height: 90), score: 0.94)
        next.appearance = histogram(bin: 7)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<2 {
            snap = engine.update(
                detections: [next], rgbWidth: 200, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.overlays.count, 1)
        XCTAssertGreaterThan(snap.overlays[0].uniqueID, 100)
        XCTAssertFalse((1...7).contains(snap.overlays[0].uniqueID))
    }

    func testWalkingPersonKeepsIDThroughJitterAndFiveFrameOcclusion() {
        let engine = HeadcountEngine()
        let appearance = histogram(bin: 4)
        var box = Box(x: 24, y: 20, width: 42, height: 110)
        var snap = HeadcountSnapshot.zero
        for step in 0..<6 {
            var det = Detection(box: box, score: 0.88)
            det.appearance = appearance
            snap = engine.update(
                detections: [det], rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            box = Box(
                x: box.x + 11 + Float(step % 2),
                y: box.y + Float((step % 3) - 1),
                width: 42,
                height: 110
            )
        }
        XCTAssertEqual(snap.overlays.count, 1)
        let id = snap.overlays[0].uniqueID
        XCTAssertEqual(snap.uniqueCount, 1)

        for _ in 0..<5 {
            snap = engine.update(
                detections: [], rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 1)

        var returned = Detection(box: box, score: 0.86)
        returned.appearance = appearance
        for _ in 0..<2 {
            snap = engine.update(
                detections: [returned], rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(snap.overlays.first?.uniqueID, id)
    }

    func testSingleFrameDipDoesNotPurgeOrRecycleIDs() {
        let engine = HeadcountEngine()
        var people: [Detection] = []
        for i in 0..<4 {
            var det = Detection(box: Box(x: Float(10 + i * 42), y: 20, width: 30, height: 86), score: 0.91)
            det.appearance = histogram(bin: i + 1)
            people.append(det)
        }
        var snap = HeadcountSnapshot.zero
        for _ in 0..<2 {
            snap = engine.update(
                detections: people, rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        let ids = Set(snap.overlays.map(\.uniqueID))

        _ = engine.update(
            detections: [], rgbWidth: 240, rgbHeight: 160,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        for _ in 0..<2 {
            snap = engine.update(
                detections: people, rgbWidth: 240, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)), ids)
    }

    func testGhostBoxesAreHiddenAfterTwoUnseenFrames() {
        let engine = HeadcountEngine()
        let person = Detection(box: Box(x: 30, y: 18, width: 40, height: 100), score: 0.9)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<2 {
            snap = engine.update(
                detections: [person], rgbWidth: 200, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.overlays.count, 1)

        for missed in 1...4 {
            snap = engine.update(
                detections: [], rgbWidth: 200, rgbHeight: 160,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            if missed > 2 {
                XCTAssertTrue(snap.overlays.isEmpty, "ghost box still drawn after \(missed) unseen frames")
                XCTAssertEqual(snap.inViewCount, 0)
            }
            XCTAssertEqual(snap.uniqueCount, 1)
        }
    }

    private func histogram(bin: Int) -> [Float] {
        var values = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
        values[bin] = 1
        return values
    }
}
