import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class LightingTests: XCTestCase {
    func testMixedLightingDetectedWhenShadowsAndHighlightsShareAFrame() {
        let width = 32
        let height = 16
        var luma = Array(repeating: Float(0.08), count: width * height)
        for i in (width * height / 2)..<luma.count {
            luma[i] = 0.95
        }
        let stats = LightingMath.analyze(luma: luma, width: width, height: height)
        XCTAssertTrue(stats.mixedLighting)
        XCTAssertGreaterThan(stats.shadowFraction, 0.4)
        XCTAssertGreaterThan(stats.highlightFraction, 0.4)
        XCTAssertGreaterThan(stats.dynamicRange, 0.7)
    }

    func testDarkSceneRaisesGainAndShadowLift() {
        let luma = Array(repeating: Float(0.07), count: 64)
        let stats = LightingMath.analyze(luma: luma, width: 8, height: 8)
        XCTAssertTrue(stats.veryDark)
        let tone = LightingMath.toneParameters(for: stats)
        XCTAssertGreaterThan(tone.gain, 1.5)
        XCTAssertGreaterThan(tone.shadowLift, 0.2)
        XCTAssertGreaterThan(tone.denoise, 0.4)
    }

    func testBrightSceneCompressesHighlights() {
        let luma = Array(repeating: Float(0.92), count: 64)
        let stats = LightingMath.analyze(luma: luma, width: 8, height: 8)
        XCTAssertTrue(stats.veryBright)
        let tone = LightingMath.toneParameters(for: stats)
        XCTAssertGreaterThan(tone.highlightCompress, 0.15)
        XCTAssertLessThan(tone.gain, 1.0)
    }

    func testCLAHEIncreasesLocalContrastOnFlatDarkTile() {
        let width = 32
        let height = 32
        var luma = Array(repeating: Float(0.12), count: width * height)
        for y in 8..<24 {
            for x in 8..<24 {
                luma[y * width + x] = 0.18
            }
        }
        let out = LightingMath.clahe(luma: luma, width: width, height: height, tilesX: 4, tilesY: 4, clipLimit: 3.0)
        let before = LightingMath.percentile(luma, 0.95) - LightingMath.percentile(luma, 0.05)
        let after = LightingMath.percentile(out, 0.95) - LightingMath.percentile(out, 0.05)
        XCTAssertGreaterThan(after, before)
        XCTAssertEqual(out.count, luma.count)
        XCTAssertTrue(out.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    func testRetinexKeepsValuesInRange() {
        let width = 16
        let height = 16
        var luma = Array(repeating: Float(0.2), count: width * height)
        for i in 0..<luma.count where i % 3 == 0 { luma[i] = 0.7 }
        let out = LightingMath.retinex(luma: luma, width: width, height: height, radius: 3)
        XCTAssertEqual(out.count, luma.count)
        XCTAssertTrue(out.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    func testFlickerScoreRisesOnOscillatingMeans() {
        let steady = LightingMath.flickerScore([0.40, 0.41, 0.40, 0.41, 0.40, 0.40])
        let flicker = LightingMath.flickerScore([0.30, 0.48, 0.29, 0.50, 0.28, 0.49, 0.31])
        XCTAssertGreaterThan(flicker, steady)
        XCTAssertGreaterThan(flicker, 0.2)
    }

    func testEnhanceLumaLiftsDarkPixelsWithoutBlowingHighlightsFully() {
        let width = 16
        let height = 8
        var luma = Array(repeating: Float(0.06), count: width * height)
        for i in 0..<(width * 2) { luma[i] = 0.97 }
        let stats = LightingMath.analyze(luma: luma, width: width, height: height)
        let enhanced = LightingMath.enhanceLuma(luma: luma, width: width, height: height, stats: stats)
        let darkMean = enhanced[(width * 4)..<(width * 8)].reduce(0, +) / Float(width * 4)
        XCTAssertGreaterThan(darkMean, 0.10)
        XCTAssertTrue(enhanced.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    func testColorCastIsNeutralOnGray() {
        let luma = Array(repeating: Float(0.4), count: 16)
        let stats = LightingMath.analyze(luma: luma, width: 4, height: 4, meanRGB: (0.4, 0.4, 0.4))
        XCTAssertEqual(stats.colorCastR, 1, accuracy: 0.001)
        XCTAssertEqual(stats.colorCastG, 1, accuracy: 0.001)
        XCTAssertEqual(stats.colorCastB, 1, accuracy: 0.001)
    }
}
