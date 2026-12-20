import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class YOLOPersonDecoderTests: XCTestCase {
    func testKeepsPersonClassAndDropsOtherClasses() {
        // Two NMS rows: person and a non-person class.
        let values: [Float] = [
            10, 20, 50, 80, 0.91, 0,
            12, 22, 40, 70, 0.88, 2,
        ]
        let boxes = YOLOPersonDecoder.decode(
            values: values,
            shape: [2, 6],
            imageWidth: 100,
            imageHeight: 100,
            confidence: 0.30
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].classIndex, 0)
        XCTAssertEqual(boxes[0].score, 0.91, accuracy: 0.001)
        XCTAssertEqual(boxes[0].x, 10, accuracy: 0.01)
        XCTAssertEqual(boxes[0].width, 40, accuracy: 0.01)
    }

    func testDecodesUltralyticsCoordinatesAndConfidence() {
        // One person, one car. Coordinates are normalized center xywh.
        let coordinates: [Float] = [
            0.50, 0.40, 0.20, 0.40,
            0.20, 0.20, 0.10, 0.10,
        ]
        var confidence = Array(repeating: Float(0), count: 2 * 80)
        confidence[0] = 0.84 // person
        confidence[80 + 2] = 0.77 // car
        let boxes = YOLOPersonDecoder.decodeCoordinatesConfidence(
            coordinates: coordinates,
            coordinateShape: [2, 4],
            confidence: confidence,
            confidenceShape: [2, 80],
            imageWidth: 200,
            imageHeight: 100,
            confidenceThreshold: 0.30
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].classIndex, 0)
        XCTAssertEqual(boxes[0].x, 80, accuracy: 0.5)
        XCTAssertEqual(boxes[0].y, 20, accuracy: 0.5)
        XCTAssertEqual(boxes[0].width, 40, accuracy: 0.5)
        XCTAssertEqual(boxes[0].height, 40, accuracy: 0.5)
    }

    func testNMSSuppressesOverlappingPersonBoxes() {
        let boxes = [
            YOLORawBox(x: 10, y: 10, width: 40, height: 40, score: 0.9, classIndex: 0),
            YOLORawBox(x: 12, y: 12, width: 40, height: 40, score: 0.6, classIndex: 0),
            YOLORawBox(x: 80, y: 10, width: 20, height: 20, score: 0.7, classIndex: 0),
        ]
        let kept = YOLOPersonDecoder.nms(boxes, iouThreshold: 0.45)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept[0].score, 0.9, accuracy: 0.001)
        XCTAssertEqual(kept[1].score, 0.7, accuracy: 0.001)
    }
}
