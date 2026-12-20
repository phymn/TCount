import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class ProjectionAndReIDTests: XCTestCase {
    func testScaleFitLetterboxUnmapsACenteredPerson() {
        // Oriented portrait 480×640 fitted into 640×640 leaves 80 px pads on the sides.
        let fitted = LetterboxMap.unmap(
            modelX: 80.0 / 640.0,
            modelY: 0.25,
            modelWidth: 120.0 / 640.0,
            modelHeight: 0.40,
            orientedWidth: 480,
            orientedHeight: 640
        )
        XCTAssertEqual(fitted.x, 0, accuracy: 0.01)
        XCTAssertEqual(fitted.y, 0.25, accuracy: 0.01)
        XCTAssertEqual(fitted.width, 0.25, accuracy: 0.01)
        XCTAssertEqual(fitted.height, 0.40, accuracy: 0.01)
    }

    func testARKitPortraitPersonProjectsTallerThanWide() {
        // Standing person in a landscape ARKit buffer: height runs along buffer width.
        let bufferBox = Box(x: 700, y: 560, width: 520, height: 220)
        let rect = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1920,
            bufferHeight: 1440,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .right
        )
        XCTAssertGreaterThan(rect.height, rect.width * 1.4)
        XCTAssertGreaterThan(rect.width, 40)
    }

    func testTelephotoPortraitBufferKeepsPersonAspect() {
        let bufferBox = Box(x: 520, y: 640, width: 280, height: 620)
        let rect = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1440,
            bufferHeight: 1920,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .up
        )
        XCTAssertGreaterThan(rect.height, rect.width * 1.4)
        XCTAssertGreaterThan(rect.width, 40)
    }

    func testTelephotoLandscapeBufferUsesTheSamePortraitProjectionAsARKit() {
        let bufferBox = Box(x: 700, y: 560, width: 520, height: 220)
        let arkit = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1920,
            bufferHeight: 1440,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .right
        )
        let telephoto = OverlayProjection.viewportRect(
            bufferBox: bufferBox,
            bufferWidth: 1920,
            bufferHeight: 1440,
            viewportWidth: 390,
            viewportHeight: 844,
            orientation: .right
        )
        XCTAssertEqual(arkit.x, telephoto.x, accuracy: 0.1)
        XCTAssertEqual(arkit.width, telephoto.width, accuracy: 0.1)
        XCTAssertGreaterThan(telephoto.height, telephoto.width)
    }

    func testLedgerReidentifiesWithoutWorldPose() {
        let ledger = UniquePersonLedger()
        var appearance = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
        appearance[3] = 0.6
        appearance[11] = 0.4
        ledger.beginFrame()
        let first = ledger.register(
            box: Box(x: 40, y: 30, width: 50, height: 120),
            world: nil,
            appearance: appearance,
            existingID: nil
        )
        for _ in 0..<30 {
            ledger.beginFrame()
        }
        let again = ledger.register(
            box: Box(x: 48, y: 34, width: 52, height: 118),
            world: nil,
            appearance: appearance,
            existingID: nil
        )
        XCTAssertEqual(again, first)
        XCTAssertEqual(ledger.uniqueCount, 1)
    }

    func testAutoLensStaysOnWideForACrowd() {
        let lens = AutoLensController(supportedZooms: [0.5, 1, 2, 5], lidarAvailable: true)
        var t: TimeInterval = 0
        var decision = lens.decision()
        for _ in 0..<10 {
            t += 0.5
            decision = lens.update(hint: LensHint(
                personCount: 4,
                smallestHeightFraction: 0.06,
                largestHeightFraction: 0.09,
                medianDepthMeters: 6,
                timestamp: t
            ))
        }
        XCTAssertEqual(decision.uiZoom, 1, accuracy: 0.01)
        XCTAssertTrue(decision.useARKit)
    }
}
