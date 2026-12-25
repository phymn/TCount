import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class ShadowRejectionTests: XCTestCase {
    private let rgbW = 160
    private let rgbH = 120
    private let box = Box(x: 40, y: 24, width: 48, height: 72)

    func testFlatShadowOnAVerticalWallIsRejected() {
        let depth = map { _, _ in 3.2 }
        let result = filter(depth: depth, score: 0.91)
        XCTAssertEqual(result.rejectedReason, "shadow-or-reflection")
        XCTAssertFalse(result.isAccepted)
    }

    func testFlatShadowOnAPerspectiveFloorIsRejected() {
        let depth = map { x, y in 1.6 + 0.012 * Float(x) + 0.018 * Float(y) }
        let result = filter(depth: depth, score: 0.88)
        XCTAssertEqual(result.rejectedReason, "shadow-or-reflection")
    }

    func testFlatReflectionOnGlassIsRejected() {
        let depth = map { x, y in 2.3 + 0.003 * Float(x) - 0.001 * Float(y) }
        let result = filter(depth: depth, score: 0.84)
        XCTAssertEqual(result.rejectedReason, "shadow-or-reflection")
    }

    func testRealPersonInAnOpenRoomIsAccepted() {
        var meters = Array(repeating: Float(3.2), count: 80 * 60)
        paint(&meters, z: 2.45)
        let result = filter(depth: DepthMap(width: 80, height: 60, meters: meters, confidence: confident()), score: 0.9)
        XCTAssertTrue(result.isAccepted)
        XCTAssertNil(result.rejectedReason)
    }

    func testPersonLeaningAgainstAWallIsAccepted() {
        var meters = Array(repeating: Float(2.40), count: 80 * 60)
        paint(&meters, z: 2.22)
        let result = filter(depth: DepthMap(width: 80, height: 60, meters: meters, confidence: confident()), score: 0.86)
        XCTAssertTrue(result.isAccepted)
    }

    func testCrowdedBordersAreNotFalseRejections() {
        var meters = Array(repeating: Float(3.0), count: 80 * 60)
        paint(&meters, z: 2.0)
        // Adjacent people occupy the border samples at conflicting depths.
        for y in 0..<60 {
            for x in 0..<18 { meters[y * 80 + x] = 1.25 }
            for x in 42..<80 { meters[y * 80 + x] = 2.75 }
        }
        for x in 0..<80 {
            for y in 0..<10 { meters[y * 80 + x] = (x % 2 == 0) ? 1.4 : 2.6 }
        }
        let result = filter(depth: DepthMap(width: 80, height: 60, meters: meters, confidence: confident()), score: 0.9)
        XCTAssertTrue(result.isAccepted)
    }

    func testPersonBeyondLiDARRangeIsAccepted() {
        let depth = map { _, _ in 5.6 }
        let result = filter(depth: depth, score: 0.8)
        XCTAssertTrue(result.isAccepted)
    }

    func testLowLightUniformShadowWithoutLiDARIsRejected() {
        var shadow = Detection(box: box, score: 0.42)
        shadow.interiorLumaMean = 0.04
        shadow.interiorLumaVariance = 0.0003
        let result = ShadowRejectionFilter.apply(
            detections: [shadow],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: nil
        )[0]
        XCTAssertEqual(result.rejectedReason, "shadow-or-reflection")

        var person = shadow
        person.score = 0.72
        let kept = ShadowRejectionFilter.apply(
            detections: [person],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: nil
        )[0]
        XCTAssertTrue(kept.isAccepted)
    }

    private func filter(depth: DepthMap, score: Float) -> Detection {
        var det = Detection(box: box, score: score)
        det.source = .coreML
        return ShadowRejectionFilter.apply(
            detections: [det],
            rgbWidth: rgbW,
            rgbHeight: rgbH,
            depth: depth
        )[0]
    }

    private func map(_ fill: (Int, Int) -> Float) -> DepthMap {
        var meters = Array(repeating: Float(0), count: 80 * 60)
        for y in 0..<60 {
            for x in 0..<80 {
                meters[y * 80 + x] = fill(x, y)
            }
        }
        return DepthMap(width: 80, height: 60, meters: meters, confidence: confident())
    }

    private func confident() -> [UInt8] {
        Array(repeating: 2, count: 80 * 60)
    }

    private func paint(_ meters: inout [Float], z: Float) {
        let x0 = Int((box.x / Float(rgbW) * 80).rounded())
        let y0 = Int((box.y / Float(rgbH) * 60).rounded())
        let x1 = Int((box.maxX / Float(rgbW) * 80).rounded())
        let y1 = Int((box.maxY / Float(rgbH) * 60).rounded())
        let insetX = max(2, (x1 - x0) / 5)
        let insetY = max(2, (y1 - y0) / 5)
        for y in (y0 + insetY)..<(y1 - insetY) {
            for x in (x0 + insetX)..<(x1 - insetX) where y >= 0 && x >= 0 && y < 60 && x < 80 {
                meters[y * 80 + x] = z
            }
        }
    }
}
