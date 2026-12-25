import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class LightingConversionTests: XCTestCase {
    func testFullRangeBlackAndWhite() {
        let black = ColorConversion.rgbFromYCbCr(y: 0, cb: 0.5, cr: 0.5, videoRange: false)
        XCTAssertEqual(black.r, 0, accuracy: 0.02)
        XCTAssertEqual(black.g, 0, accuracy: 0.02)
        XCTAssertEqual(black.b, 0, accuracy: 0.02)

        let white = ColorConversion.rgbFromYCbCr(y: 1, cb: 0.5, cr: 0.5, videoRange: false)
        XCTAssertEqual(white.r, 1, accuracy: 0.02)
        XCTAssertEqual(white.g, 1, accuracy: 0.02)
        XCTAssertEqual(white.b, 1, accuracy: 0.02)
    }

    func testFullRangeNeutralGrayStaysGray() {
        let gray = ColorConversion.rgbFromYCbCr(y: 0.45, cb: 0.5, cr: 0.5, videoRange: false)
        XCTAssertEqual(gray.r, 0.45, accuracy: 0.02)
        XCTAssertEqual(gray.g, 0.45, accuracy: 0.02)
        XCTAssertEqual(gray.b, 0.45, accuracy: 0.02)
    }

    func testVideoRangeLiftsStudioBlackAboveZero() {
        // Video-range Y=16/255 is black; converting as full-range would stay too dark.
        let black = ColorConversion.rgbFromYCbCr(y: 16 / 255, cb: 128 / 255, cr: 128 / 255, videoRange: true)
        XCTAssertEqual(black.r, 0, accuracy: 0.03)
        XCTAssertEqual(black.g, 0, accuracy: 0.03)
        XCTAssertEqual(black.b, 0, accuracy: 0.03)

        let white = ColorConversion.rgbFromYCbCr(y: 235 / 255, cb: 128 / 255, cr: 128 / 255, videoRange: true)
        XCTAssertEqual(white.r, 1, accuracy: 0.03)
        XCTAssertEqual(white.g, 1, accuracy: 0.03)
        XCTAssertEqual(white.b, 1, accuracy: 0.03)
    }

    func testChromaShiftsHue() {
        let reddish = ColorConversion.rgbFromYCbCr(y: 0.5, cb: 0.5, cr: 0.8, videoRange: false)
        XCTAssertGreaterThan(reddish.r, reddish.b)
        let bluish = ColorConversion.rgbFromYCbCr(y: 0.5, cb: 0.8, cr: 0.5, videoRange: false)
        XCTAssertGreaterThan(bluish.b, bluish.r)
    }

    func testShadowLiftStillAppliesAfterDarkLumaAnalysis() {
        let luma = Array(repeating: Float(0.08), count: 64)
        let stats = LightingMath.analyze(luma: luma, width: 8, height: 8)
        let tone = LightingMath.toneParameters(for: stats)
        XCTAssertGreaterThan(tone.shadowLift, 0.2)
        XCTAssertGreaterThan(tone.gain, 1.2)
    }
}
