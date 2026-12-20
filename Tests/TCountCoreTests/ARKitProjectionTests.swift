import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class ARKitProjectionTests: XCTestCase {
    func testModelCoordinatesAreNormalizedCenterXYWH() {
        // Ultralytics Core ML NMS: [x, y, width, height] center, normalized 0...1, top-left origin.
        let boxes = YOLOPersonDecoder.decodeCoordinatesConfidence(
            coordinates: [0.50, 0.40, 0.20, 0.50],
            coordinateShape: [1, 4],
            confidence: {
                var values = Array(repeating: Float(0), count: 80)
                values[0] = 0.91
                return values
            }(),
            confidenceShape: [1, 80],
            imageWidth: 640,
            imageHeight: 640,
            confidenceThreshold: 0.25
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].x, 0.40 * 640, accuracy: 0.5)
        XCTAssertEqual(boxes[0].y, 0.15 * 640, accuracy: 0.5)
        XCTAssertEqual(boxes[0].width, 0.20 * 640, accuracy: 0.5)
        XCTAssertEqual(boxes[0].height, 0.50 * 640, accuracy: 0.5)
    }

    func testARKitStandingPersonProjectsUprightAndCentered() {
        // Landscape 1920×1440. Oriented portrait is 1440×1920, letterboxed into 640×640.
        // A standing person occupies the middle of the portrait view.
        let oriented = VisionCoordinateMap.orientedSize(bufferWidth: 1920, bufferHeight: 1440, orientation: .right)
        let fit = LetterboxMap.fit(orientedWidth: oriented.width, orientedHeight: oriented.height)
        let personW: Float = 0.28
        let personH: Float = 0.62
        let orientedX: Float = 0.50 - personW * 0.5
        let orientedY: Float = 0.48 - personH * 0.5
        let modelX = (fit.padX + orientedX * fit.contentWidth) / fit.modelSide
        let modelY = (fit.padY + orientedY * fit.contentHeight) / fit.modelSide
        let modelW = personW * fit.contentWidth / fit.modelSide
        let modelH = personH * fit.contentHeight / fit.modelSide

        let bufferBox = PersonBoxPipeline.bufferBox(
            modelCenterX: modelX + modelW * 0.5,
            modelCenterY: modelY + modelH * 0.5,
            modelWidth: modelW,
            modelHeight: modelH,
            bufferWidth: 1920,
            bufferHeight: 1440,
            orientation: .right
        )
        let viewportW: Float = 390
        let viewportH: Float = 844
        let transform = DisplayProjection.portraitAspectFill(
            imageWidth: 1920, imageHeight: 1440,
            viewportWidth: viewportW, viewportHeight: viewportH
        )
        let rect = DisplayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1920, bufferHeight: 1440,
            viewportWidth: viewportW, viewportHeight: viewportH,
            transform: transform
        )
        XCTAssertGreaterThan(rect.height, rect.width)
        XCTAssertEqual(rect.midX, viewportW * 0.50, accuracy: viewportW * 0.01)
        XCTAssertEqual(rect.midY, viewportH * 0.48, accuracy: viewportH * 0.01)
        XCTAssertEqual(rect.width / viewportW, personW * fittedWidthScale(viewportW, viewportH), accuracy: 0.02)
    }

    func testTelephotoPortraitPersonStaysUpright() {
        let bufferBox = PersonBoxPipeline.bufferBox(
            modelCenterX: 0.50,
            modelCenterY: 0.46,
            modelWidth: 0.22,
            modelHeight: 0.58,
            bufferWidth: 720,
            bufferHeight: 1280,
            orientation: .up
        )
        let rect = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 720,
            bufferHeight: 1280,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .up
        )
        XCTAssertGreaterThan(rect.height, rect.width)
        XCTAssertEqual(rect.midX, 195, accuracy: 8)
    }

    func testClearYOLOPersonSurvivesFlatAndFarDepth() {
        let w = 80
        let h = 60
        let depth = DepthMap(
            width: w, height: h,
            meters: Array(repeating: 6.2, count: w * h),
            confidence: Array(repeating: 0, count: w * h)
        )
        var person = Detection(box: Box(x: 50, y: 16, width: 28, height: 70), score: 0.72)
        person.source = .coreML
        let fused = DepthFusion.fuse(
            detections: [person],
            rgbWidth: 160,
            rgbHeight: 120,
            depth: depth,
            intrinsics: CameraIntrinsics(fx: 140, fy: 140, cx: 80, cy: 60, imageWidth: 160, imageHeight: 120)
        )
        XCTAssertTrue(fused[0].isAccepted)
        XCTAssertNil(fused[0].rejectedReason)
    }

    private func fittedWidthScale(_ viewportW: Float, _ viewportH: Float) -> Float {
        let orientedW: Float = 1440
        let orientedH: Float = 1920
        let scale = max(viewportW / orientedW, viewportH / orientedH)
        return orientedW * scale / viewportW
    }
}
