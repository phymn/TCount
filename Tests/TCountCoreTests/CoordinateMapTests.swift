import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class CoordinateMapTests: XCTestCase {
    /// Landscape ARKit buffer. Portrait Vision boxes must rotate back into this space.
    private let bufferW: Float = 1920
    private let bufferH: Float = 1440

    func testRightOrientationMapsPortraitCenterToLandscapeCenter() {
        // Full-frame Vision box stays the full buffer after any orientation.
        let box = VisionCoordinateMap.bufferBox(
            visionX: 0, visionY: 0, visionWidth: 1, visionHeight: 1,
            orientation: .right,
            bufferWidth: bufferW,
            bufferHeight: bufferH
        )
        XCTAssertEqual(box.x, 0, accuracy: 0.5)
        XCTAssertEqual(box.y, 0, accuracy: 0.5)
        XCTAssertEqual(box.width, bufferW, accuracy: 0.5)
        XCTAssertEqual(box.height, bufferH, accuracy: 0.5)
    }

    func testRightOrientationRotatesPortraitTopLeftIntoLandscape() {
        // Oriented portrait image is 1440 x 1920. A box in the portrait top-left
        // must land on the landscape buffer's top-right after undoing .right (90° CW).
        let box = VisionCoordinateMap.bufferBox(
            visionX: 0.0,
            visionY: 0.8,          // near the top of the portrait image (bottom-left origin)
            visionWidth: 0.2,
            visionHeight: 0.2,
            orientation: .right,
            bufferWidth: bufferW,
            bufferHeight: bufferH
        )
        // .right means the raw buffer is rotated 90° CW to become upright.
        // Portrait top-left therefore comes from the landscape buffer's bottom-left.
        XCTAssertLessThan(box.midX, bufferW * 0.3)
        XCTAssertGreaterThan(box.midY, bufferH * 0.7)
        // Oriented height becomes buffer width, oriented width becomes buffer height.
        XCTAssertEqual(box.width, 0.2 * bufferW, accuracy: 1.0)
        XCTAssertEqual(box.height, 0.2 * bufferH, accuracy: 1.0)
    }

    func testUpOrientationKeepsLandscapeCoordinates() {
        let box = VisionCoordinateMap.bufferBox(
            visionX: 0.10,
            visionY: 0.20,
            visionWidth: 0.30,
            visionHeight: 0.40,
            orientation: .up,
            bufferWidth: bufferW,
            bufferHeight: bufferH
        )
        XCTAssertEqual(box.x, 0.10 * bufferW, accuracy: 0.5)
        XCTAssertEqual(box.y, (1 - 0.20 - 0.40) * bufferH, accuracy: 0.5)
        XCTAssertEqual(box.width, 0.30 * bufferW, accuracy: 0.5)
        XCTAssertEqual(box.height, 0.40 * bufferH, accuracy: 0.5)
    }

    func testLeftAndDownOrientationsStayInsideTheBuffer() {
        for orientation: ImageOrientation in [.left, .down, .upMirrored, .downMirrored, .leftMirrored, .rightMirrored] {
            let box = VisionCoordinateMap.bufferBox(
                visionX: 0.25, visionY: 0.25, visionWidth: 0.20, visionHeight: 0.30,
                orientation: orientation,
                bufferWidth: bufferW,
                bufferHeight: bufferH
            )
            XCTAssertGreaterThanOrEqual(box.x, 0)
            XCTAssertGreaterThanOrEqual(box.y, 0)
            XCTAssertLessThanOrEqual(box.maxX, bufferW + 0.5)
            XCTAssertLessThanOrEqual(box.maxY, bufferH + 0.5)
            XCTAssertGreaterThan(box.width, 1)
            XCTAssertGreaterThan(box.height, 1)
        }
    }

    func testOrientedSizeSwapsForRightAndLeft() {
        let right = VisionCoordinateMap.orientedSize(bufferWidth: 1920, bufferHeight: 1440, orientation: .right)
        XCTAssertEqual(right.width, 1440)
        XCTAssertEqual(right.height, 1920)
        let up = VisionCoordinateMap.orientedSize(bufferWidth: 1920, bufferHeight: 1440, orientation: .up)
        XCTAssertEqual(up.width, 1920)
        XCTAssertEqual(up.height, 1440)
    }

    func testNaivePortraitMultiplyWouldMissTheLandscapePerson() {
        // The old bug: multiply portrait normalized coords by landscape width/height.
        let visionX: Float = 0.35
        let visionY: Float = 0.40
        let visionW: Float = 0.30
        let visionH: Float = 0.45
        let naive = Box(
            x: visionX * bufferW,
            y: (1 - visionY - visionH) * bufferH,
            width: visionW * bufferW,
            height: visionH * bufferH
        )
        let fixed = VisionCoordinateMap.bufferBox(
            visionX: visionX, visionY: visionY, visionWidth: visionW, visionHeight: visionH,
            orientation: .right,
            bufferWidth: bufferW,
            bufferHeight: bufferH
        )
        XCTAssertGreaterThan(naive.iou(fixed), -1) // keep both boxes alive
        XCTAssertLessThan(naive.iou(fixed), 0.35, "Unrotated portrait boxes land on the wrong landscape pixels")
    }
}
