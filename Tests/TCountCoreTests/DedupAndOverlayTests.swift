import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class DedupAndOverlayTests: XCTestCase {
    func testFourPeopleWithDuplicateDetectorBoxesStayAtFour() {
        // Four real people. Each also has a slightly offset upper-body and pose box.
        var detections: [Detection] = []
        let origins: [(Float, Float)] = [(20, 30), (90, 34), (160, 28), (230, 40)]
        for (x, y) in origins {
            var full = Detection(box: Box(x: x, y: y, width: 48, height: 110), score: 0.90)
            full.source = .fullBody
            var upper = Detection(box: Box(x: x + 4, y: y + 2, width: 40, height: 52), score: 0.84)
            upper.source = .upperBody
            var pose = Detection(box: Box(x: x + 6, y: y + 8, width: 36, height: 70), score: 0.70)
            pose.source = .pose
            detections.append(contentsOf: [full, upper, pose])
        }
        XCTAssertEqual(detections.count, 12)

        let merged = DepthFusion.mergeOverlappingPeople(detections)
        XCTAssertEqual(merged.count, 4)

        let engine = HeadcountEngine()
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: detections,
                rgbWidth: 320,
                rgbHeight: 180,
                depth: nil,
                intrinsics: nil,
                lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.inViewCount, 4)
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertNotEqual(snap.uniqueCount, 7)
    }

    func testFurnitureDepthSpreadDoesNotSplitOnePerson() {
        // One seated person: table in front is closer, wall behind is farther,
        // but the clusters are stacked in depth rather than two side-by-side bodies.
        var meters = Array(repeating: Float(2.8), count: 80 * 60)
        for y in 28..<50 {
            for x in 24..<56 { meters[y * 80 + x] = 1.6 } // table
        }
        for y in 10..<30 {
            for x in 28..<52 { meters[y * 80 + x] = 2.2 } // person
        }
        let depth = DepthMap(width: 80, height: 60, meters: meters)
        let person = Detection(box: Box(x: 48, y: 20, width: 64, height: 80), score: 0.9)
        let split = DepthFusion.splitOverlapping(
            detections: [person],
            rgbWidth: 160,
            rgbHeight: 120,
            depth: depth
        )
        XCTAssertEqual(split.filter(\.isAccepted).count, 1)
    }

    func testOverlayProjectionKeepsCenterPersonNearViewportCenter() {
        let bufferBox = Box(x: 860, y: 620, width: 200, height: 200)
        let rect = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1920,
            bufferHeight: 1440,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .right
        )
        XCTAssertGreaterThan(rect.width, 20)
        XCTAssertGreaterThan(rect.height, 20)
        XCTAssertGreaterThan(rect.midX, 80)
        XCTAssertLessThan(rect.midX, 310)
        XCTAssertGreaterThan(rect.midY, 200)
        XCTAssertLessThan(rect.midY, 640)
    }

    func testWorldUnprojectIdentityCamera() {
        let intrinsics = CameraIntrinsics(fx: 100, fy: 100, cx: 50, cy: 40, imageWidth: 100, imageHeight: 80)
        let world = WorldUnproject.worldPoint(
            pixelX: 50, pixelY: 40, depthMeters: 2,
            intrinsics: intrinsics, pose: .identity
        )
        XCTAssertEqual(world.x, 0, accuracy: 0.001)
        XCTAssertEqual(world.y, 0, accuracy: 0.001)
        XCTAssertEqual(world.z, -2, accuracy: 0.001)
    }
}
