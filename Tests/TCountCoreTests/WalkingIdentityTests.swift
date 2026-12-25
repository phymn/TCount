import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class WalkingIdentityTests: XCTestCase {
    func testOneWalkerWithPeriodicMissesKeepsOneID() {
        let engine = HeadcountEngine()
        let appearance = histogram(4)
        var x: Float = 30
        var worldX: Float = -1.2
        var snap = HeadcountSnapshot.zero
        for frame in 0..<280 {
            let visible = (frame % 40) < 8
            if visible {
                snap = step(engine, x: x, worldX: worldX, appearance: appearance)
            } else {
                snap = engine.update(detections: [], rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false)
            }
            x += 1.1
            worldX += 0.045
        }
        XCTAssertEqual(snap.uniqueCount, 1, "one walker was counted \(snap.uniqueCount) times")
    }

    func testContinuousWalkTowardAwayAndAcrossKeepsOneID() {
        let engine = HeadcountEngine()
        let appearance = histogram(5)
        var snap = HeadcountSnapshot.zero
        for frame in 0..<90 {
            let z = -1.4 - Float(frame) * 0.02
            let x = 40 + Float(frame) * 1.4
            snap = step(engine, x: x, worldX: -0.4 + Float(frame) * 0.03, worldZ: z, appearance: appearance, depth: -z)
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)).count, snap.overlays.count)
    }

    func testBriefMissAndOcclusionKeepTheSameID() {
        let engine = HeadcountEngine()
        let appearance = histogram(6)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<4 {
            snap = step(engine, x: 50, worldX: 0.2, appearance: appearance)
        }
        let id = snap.overlays.first?.uniqueID
        for _ in 0..<12 {
            _ = engine.update(detections: [], rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false)
        }
        for _ in 0..<3 {
            snap = step(engine, x: 58, worldX: 0.45, appearance: appearance)
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        XCTAssertEqual(snap.overlays.first?.uniqueID, id)
    }

    func testTwoPeopleSideBySideStaySeparate() {
        let engine = HeadcountEngine()
        var snap = HeadcountSnapshot.zero
        for _ in 0..<6 {
            snap = engine.update(
                detections: [
                    person(x: 30, worldX: -0.4, appearance: histogram(2)),
                    person(x: 150, worldX: 0.5, appearance: histogram(9))
                ],
                rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 2)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)).count, 2)
    }

    func testCrossingPeopleStaySeparate() {
        let engine = HeadcountEngine()
        var snap = HeadcountSnapshot.zero
        for frame in 0..<24 {
            let t = Float(frame)
            snap = engine.update(
                detections: [
                    person(x: 40 + t * 6, worldX: -0.8 + t * 0.06, appearance: histogram(1)),
                    person(x: 200 - t * 6, worldX: 0.8 - t * 0.06, appearance: histogram(11))
                ],
                rgbWidth: 360, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 2)
    }

    func testOnePersonEnteringAsAnotherLeavesCountsTwo() {
        let engine = HeadcountEngine()
        var snap = HeadcountSnapshot.zero
        for _ in 0..<4 {
            snap = step(engine, x: 40, worldX: -0.6, appearance: histogram(3))
        }
        XCTAssertEqual(snap.uniqueCount, 1)
        for _ in 0..<40 {
            _ = engine.update(detections: [], rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false)
        }
        for _ in 0..<4 {
            snap = step(engine, x: 180, worldX: 1.4, appearance: histogram(14))
        }
        XCTAssertEqual(snap.uniqueCount, 2)
    }

    func testLiDAROffContinuousWalkKeepsOneID() {
        let engine = HeadcountEngine()
        var snap = HeadcountSnapshot.zero
        var x: Float = 24
        for _ in 0..<20 {
            var det = Detection(box: Box(x: x, y: 30, width: 40, height: 100), score: 0.9)
            det.appearance = histogram(7)
            snap = engine.update(detections: [det], rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false)
            x += 2
        }
        XCTAssertEqual(snap.uniqueCount, 1)
    }

    private func step(
        _ engine: HeadcountEngine,
        x: Float,
        worldX: Float,
        worldZ: Float = -2.2,
        appearance: [Float],
        depth: Float = 2.2
    ) -> HeadcountSnapshot {
        engine.update(
            detections: [person(x: x, worldX: worldX, worldZ: worldZ, appearance: appearance, depth: depth)],
            rgbWidth: 320, rgbHeight: 240, depth: nil, intrinsics: nil, lidarEnabled: false
        )
    }

    private func person(
        x: Float,
        worldX: Float,
        worldZ: Float = -2.2,
        appearance: [Float],
        depth: Float = 2.2
    ) -> Detection {
        var det = Detection(box: Box(x: x, y: 28, width: 42, height: 110), score: 0.9)
        det.appearance = appearance
        det.world = Point3(x: worldX, y: 0.1, z: worldZ)
        det.depthMeters = depth
        return det
    }

    private func histogram(_ bin: Int) -> [Float] {
        var values = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
        values[bin] = 1
        return values
    }
}
