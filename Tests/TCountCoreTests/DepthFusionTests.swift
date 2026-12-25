import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class DepthFusionTests: XCTestCase {
    private let rgbW = 160
    private let rgbH = 120
    private let intrinsics = CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120)

    func testMetricSizeMatchesPinholeModel() {
        let box = Box(x: 40, y: 10, width: 28, height: 70)
        let size = DepthFusion.metricSize(box: box, depthMeters: 2.0, intrinsics: intrinsics)
        XCTAssertEqual(size.width, 28 * 2 / 140, accuracy: 0.0001)
        XCTAssertEqual(size.height, 70 * 2 / 140, accuracy: 0.0001)
    }

    func testHumanScaleAcceptsStandingPersonAndRejectsTinyPosterPatch() {
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .person, metricWidth: 0.45, metricHeight: 1.70))
        XCTAssertFalse(DepthFusion.isHumanScale(kind: .person, metricWidth: 1.8, metricHeight: 3.4))
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .head, metricWidth: 0.18, metricHeight: 0.22))
        XCTAssertFalse(DepthFusion.isHumanScale(kind: .head, metricWidth: 0.80, metricHeight: 0.80))
    }

    func testHumanScaleAcceptsSeatedRecliningAndUpperBodyBoxes() {
        // Reclining / landscape-buffer standing person: long side ~1.8 m, short side ~0.45 m.
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .person, metricWidth: 1.85, metricHeight: 0.48))
        // Seated / crouched.
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .person, metricWidth: 0.55, metricHeight: 0.90))
        // Upper-body only.
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .person, metricWidth: 0.40, metricHeight: 0.35))
        XCTAssertTrue(DepthFusion.isHumanScale(kind: .person, metricWidth: 0.22, metricHeight: 0.32))
        // Tiny toy / distant noise and a wall-sized blob stay rejected.
        XCTAssertFalse(DepthFusion.isHumanScale(kind: .person, metricWidth: 0.08, metricHeight: 0.10))
        XCTAssertFalse(DepthFusion.isHumanScale(kind: .person, metricWidth: 3.2, metricHeight: 2.8))
    }

    func testSeatedPersonAgainstCouchIsNotRejectedAsPoster() {
        let w = 80
        let h = 60
        var meters = Array(repeating: Float(2.40), count: w * h)
        // Couch / wall behind the person.
        for y in 8..<54 {
            for x in 18..<62 {
                meters[y * w + x] = 2.28
            }
        }
        // Seated person, only ~10 cm closer, with a little body relief.
        for y in 16..<46 {
            for x in 30..<50 {
                meters[y * w + x] = 2.16 + Float((x + y) % 5) * 0.025
            }
        }
        let depth = DepthMap(width: w, height: h, meters: meters, confidence: Array(repeating: 2, count: w * h))
        let seated = Detection(box: Box(x: 60, y: 32, width: 40, height: 60), score: 0.88)
        let fused = DepthFusion.fuse(
            detections: [seated],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: depth,
            intrinsics: intrinsics
        )
        XCTAssertEqual(fused.count, 1)
        XCTAssertTrue(fused[0].isAccepted, "A seated person slightly in front of a couch must not be treated as a poster")
        XCTAssertNil(fused[0].rejectedReason)
    }

    func testSeparateCoreMLPeopleAtCloseDepthStayDistinct() {
        var left = Detection(box: Box(x: 20, y: 20, width: 36, height: 80), score: 0.88)
        left.source = .coreML
        left.world = Point3(x: 0.0, y: 0.0, z: -0.8)
        left.depthMeters = 0.8
        var right = Detection(box: Box(x: 90, y: 22, width: 34, height: 78), score: 0.86)
        right.source = .coreML
        right.world = Point3(x: 0.30, y: 0.0, z: -0.8)
        right.depthMeters = 0.8
        let merged = DepthFusion.mergeOverlappingPeople([left, right])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(left.box.iou(right.box), 0, accuracy: 0.001)
    }

    func testDensityEstimatorStrideStaysFastAndFindsPeaks() {
        var meters = Array(repeating: Float(3.2), count: 256 * 192)
        paintBlob(&meters, width: 256, cx: 72, cy: 88, radius: 12, z: 1.6)
        paintBlob(&meters, width: 256, cx: 168, cy: 96, radius: 12, z: 1.8)
        let depth = DepthMap(width: 256, height: 192, meters: meters)
        let start = Date()
        let estimate = DensityEstimator.estimate(
            depth: depth,
            rgbWidth: 1920,
            rgbHeight: 1440,
            intrinsics: CameraIntrinsics(fx: 1400, fy: 1400, cx: 960, cy: 720, imageWidth: 1920, imageHeight: 1440),
            detections: []
        )
        let elapsedMs = Date().timeIntervalSince(start) * 1000
        XCTAssertGreaterThanOrEqual(estimate.peakCount, 2)
        XCTAssertLessThan(elapsedMs, 50)
    }

    func testOverlappingUpperBodyAndFullBodyMergeToOnePerson() {
        let full = Detection(box: Box(x: 20, y: 10, width: 40, height: 100), score: 0.80)
        let torso = Detection(box: Box(x: 24, y: 12, width: 32, height: 48), score: 0.91)
        let merged = DepthFusion.mergeOverlappingPeople([full, torso])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].score, 0.91, accuracy: 0.001)
    }

    func testPlanarPosterRejectedWhenFlatAndFlushWithWall() {
        let depth = wallDepth(person: false)
        var poster = Detection(box: Box(x: 50, y: 20, width: 40, height: 80), score: 0.94)
        let fused = DepthFusion.fuse(
            detections: [poster],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: depth,
            intrinsics: intrinsics
        )
        XCTAssertEqual(fused.count, 1)
        XCTAssertTrue(fused[0].isPlanar)
        XCTAssertEqual(fused[0].rejectedReason, "planar-background")
        poster.score = 0.1
    }

    func testRealPersonCloserThanWallIsKept() {
        let depth = wallDepth(person: true)
        let person = Detection(box: Box(x: 56, y: 18, width: 36, height: 84), score: 0.93)
        let fused = DepthFusion.fuse(
            detections: [person],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: depth,
            intrinsics: intrinsics
        )
        XCTAssertEqual(fused.count, 1)
        XCTAssertTrue(fused[0].isAccepted)
        XCTAssertNotNil(fused[0].depthMeters)
        XCTAssertLessThan(fused[0].depthMeters ?? 9, 2.2)
        XCTAssertGreaterThan(fused[0].metricHeight ?? 0, 0.7)
    }

    func testRGBOnlyFusionLeavesDetectionsUnchanged() {
        let det = Detection(box: Box(x: 1, y: 2, width: 10, height: 20), score: 0.8)
        let fused = DepthFusion.fuse(
            detections: [det],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: nil,
            intrinsics: nil
        )
        XCTAssertEqual(fused, [det])
    }

    func testBimodalDepthSplitsOverlappingCrowdBox() {
        var meters = Array(repeating: Float(3.4), count: 80 * 60)
        // Left half of a wide box is a near person, right half is farther.
        for y in 10..<50 {
            for x in 20..<38 { meters[y * 80 + x] = 1.5 }
            for x in 38..<56 { meters[y * 80 + x] = 2.6 }
        }
        let depth = DepthMap(width: 80, height: 60, meters: meters)
        let merged = Detection(box: Box(x: 40, y: 20, width: 72, height: 80), score: 0.9)
        let split = DepthFusion.splitOverlapping(
            detections: [merged],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: depth
        )
        XCTAssertGreaterThanOrEqual(split.filter(\.isAccepted).count, 2)
    }

    func testDepthRGBProjectionRoundTrip() {
        let depth = DepthMap(width: 80, height: 60, meters: Array(repeating: 2, count: 80 * 60))
        let rgb = DepthFusion.rgbPoint(depthX: 40, depthY: 30, depth: depth, rgbWidth: 160, rgbHeight: 120)
        XCTAssertEqual(rgb.x, 81, accuracy: 0.6)
        XCTAssertEqual(rgb.y, 61, accuracy: 0.6)
        let back = DepthFusion.depthPoint(rgbX: rgb.x, rgbY: rgb.y, rgbWidth: 160, rgbHeight: 120, depth: depth)
        XCTAssertEqual(back.x, 40)
        XCTAssertEqual(back.y, 30)
    }

    func testDensityEstimatorFindsTwoCloserPeaks() {
        var meters = Array(repeating: Float(3.2), count: 64 * 48)
        paintBlob(&meters, width: 64, cx: 18, cy: 22, radius: 4, z: 1.7)
        paintBlob(&meters, width: 64, cx: 44, cy: 24, radius: 4, z: 1.9)
        let depth = DepthMap(width: 64, height: 48, meters: meters)
        let estimate = DensityEstimator.estimate(
            depth: depth,
            rgbWidth: 128,
            rgbHeight: 96,
            intrinsics: CameraIntrinsics(fx: 90, fy: 90, cx: 64, cy: 48, imageWidth: 128, imageHeight: 96),
            detections: []
        )
        XCTAssertGreaterThanOrEqual(estimate.peakCount, 2)
        XCTAssertGreaterThanOrEqual(estimate.count, 2)
    }

    private func wallDepth(person: Bool) -> DepthMap {
        let w = 80
        let h = 60
        var meters = Array(repeating: Float(3.5), count: w * h)
        var confidence = Array(repeating: UInt8(2), count: w * h)
        if person {
            for y in 9..<52 {
                for x in 28..<46 {
                    meters[y * w + x] = 1.7 + Float((x + y) % 5) * 0.03
                }
            }
        } else {
            // Poster: same depth as the wall, almost no relief.
            for y in 10..<50 {
                for x in 25..<45 {
                    meters[y * w + x] = 3.49
                    confidence[y * w + x] = 2
                }
            }
        }
        return DepthMap(width: w, height: h, meters: meters, confidence: confidence)
    }

    private func paintBlob(_ meters: inout [Float], width: Int, cx: Int, cy: Int, radius: Int, z: Float) {
        let height = meters.count / width
        for y in max(0, cy - radius)...min(height - 1, cy + radius) {
            for x in max(0, cx - radius)...min(width - 1, cx + radius) {
                let dx = x - cx
                let dy = y - cy
                if dx * dx + dy * dy <= radius * radius {
                    meters[y * width + x] = z
                }
            }
        }
    }
}
