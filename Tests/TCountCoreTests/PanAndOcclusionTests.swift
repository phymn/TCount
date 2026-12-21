import XCTest
#if canImport(TCountCore)
@testable import TCountCore
#else
@testable import TCount
#endif

final class PanAndOcclusionTests: XCTestCase {
    func testTenSecondARKitPanBackRestoresOriginalIDs() {
        let engine = HeadcountEngine()
        let people = anchoredPeople()
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: people, rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertEqual(snap.overlays.count, 4)
        let original = Dictionary(uniqueKeysWithValues: snap.overlays.map { overlay in
            (overlay.uniqueID, overlay.box.midX)
        })
        let originalIDs = Set(original.keys)

        for _ in 0..<300 {
            snap = engine.update(
                detections: [], rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
            XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)).count, snap.overlays.count)
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertTrue(snap.overlays.isEmpty)

        // Pan back lands the same people at different pixels. World anchors must restore the IDs.
        let returned = people.map { person -> Detection in
            var copy = person
            copy.box = Box(
                x: person.box.x + 36,
                y: person.box.y + 8,
                width: person.box.width,
                height: person.box.height
            )
            return copy
        }
        for _ in 0..<3 {
            snap = engine.update(
                detections: returned, rgbWidth: 320, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            let ids = snap.overlays.map(\.uniqueID)
            XCTAssertEqual(Set(ids).count, ids.count)
            XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        }
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)), originalIDs)
    }

    func testWalkerDoesNotStealSeatedPeopleIDs() {
        let engine = HeadcountEngine()
        let seated = [
            seatedPerson(x: 36, bin: 1, worldX: -0.8),
            seatedPerson(x: 128, bin: 6, worldX: 0.0),
            seatedPerson(x: 220, bin: 12, worldX: 0.8)
        ]
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: seated, rgbWidth: 360, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.overlays.count, 3)
        let seatedIDs = snap.overlays.sorted { $0.box.midX < $1.box.midX }.map(\.uniqueID)
        XCTAssertEqual(Set(seatedIDs).count, 3)

        var walkerX: Float = 4
        var walkerID: Int?
        for _ in 0..<16 {
            var walker = Detection(
                box: Box(x: walkerX, y: 52, width: 46, height: 108),
                score: 0.93
            )
            walker.appearance = histogram(bin: 20)
            walker.world = Point3(x: -1.1 + walkerX * 0.01, y: 0.05, z: -1.4)
            snap = engine.update(
                detections: seated + [walker], rgbWidth: 360, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
            let ids = snap.overlays.map(\.uniqueID)
            XCTAssertEqual(Set(ids).count, ids.count)
            XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)

            let currentSeated = snap.overlays
                .filter { overlay in seatedIDs.contains(overlay.uniqueID) }
                .sorted { $0.box.midX < $1.box.midX }
                .map(\.uniqueID)
            if currentSeated.count == 3 {
                XCTAssertEqual(currentSeated, seatedIDs)
            }
            if let found = snap.overlays.first(where: { !seatedIDs.contains($0.uniqueID) }) {
                if let walkerID {
                    XCTAssertEqual(found.uniqueID, walkerID)
                } else if snap.uniqueCount == 4 {
                    walkerID = found.uniqueID
                }
            }
            walkerX += 18
        }

        for _ in 0..<3 {
            snap = engine.update(
                detections: seated, rgbWidth: 360, rgbHeight: 240,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        let after = snap.overlays.sorted { $0.box.midX < $1.box.midX }.map(\.uniqueID)
        XCTAssertEqual(after, seatedIDs)
        XCTAssertEqual(snap.uniqueCount, 4)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)).count, snap.overlays.count)
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
    }

    func testStationaryJitterIsSmoothedAndWalkersStayResponsive() {
        var smoother = AdaptiveBoxSmoother()
        let steady = Box(x: 40, y: 30, width: 50, height: 120)
        _ = smoother.update(steady, speed: 0)
        var rawTravel: Float = 0
        var smoothTravel: Float = 0
        var previousRaw = steady
        var previousSmooth = steady
        for step in 0..<12 {
            let jitter: Float = (step % 2 == 0) ? 3.5 : -3.5
            let raw = Box(x: 40 + jitter, y: 30 - jitter * 0.4, width: 50, height: 120)
            let smoothed = smoother.update(raw, speed: 0.4)
            rawTravel += abs(raw.midX - previousRaw.midX)
            smoothTravel += abs(smoothed.midX - previousSmooth.midX)
            previousRaw = raw
            previousSmooth = smoothed
        }
        XCTAssertLessThan(smoothTravel, rawTravel * 0.55)

        var moving = AdaptiveBoxSmoother()
        _ = moving.update(Box(x: 10, y: 20, width: 48, height: 110), speed: 12)
        let jumped = moving.update(Box(x: 46, y: 22, width: 48, height: 110), speed: 14)
        XCTAssertGreaterThan(jumped.x, 30)

        let engine = HeadcountEngine()
        var person = Detection(box: steady, score: 0.92)
        person.appearance = histogram(bin: 3)
        var snap = HeadcountSnapshot.zero
        for _ in 0..<3 {
            snap = engine.update(
                detections: [person], rgbWidth: 240, rgbHeight: 180,
                depth: nil, intrinsics: nil, lidarEnabled: false
            )
        }
        XCTAssertEqual(snap.overlays.count, 1)
        let before = snap.overlays[0].box
        person.box = Box(x: 44, y: 28, width: 50, height: 120)
        snap = engine.update(
            detections: [person], rgbWidth: 240, rgbHeight: 180,
            depth: nil, intrinsics: nil, lidarEnabled: false
        )
        let after = snap.overlays[0].box
        XCTAssertLessThan(abs(after.midX - before.midX), 4)
        XCTAssertLessThanOrEqual(snap.inViewCount, snap.uniqueCount)
        XCTAssertEqual(Set(snap.overlays.map(\.uniqueID)).count, snap.overlays.count)
    }

    private func anchoredPeople() -> [Detection] {
        (0..<4).map { index in
            var det = Detection(
                box: Box(x: Float(16 + index * 70), y: 28, width: 48, height: 120),
                score: 0.91
            )
            det.appearance = histogram(bin: index + 2)
            det.world = Point3(x: Float(index) * 0.7 - 1.0, y: 0.1, z: -2.0)
            return det
        }
    }

    private func seatedPerson(x: Float, bin: Int, worldX: Float) -> Detection {
        var det = Detection(box: Box(x: x, y: 48, width: 52, height: 96), score: 0.9)
        det.appearance = histogram(bin: bin)
        det.world = Point3(x: worldX, y: -0.2, z: -2.2)
        return det
    }

    private func histogram(bin: Int) -> [Float] {
        var values = Array(repeating: Float(0), count: AppearanceHistogram.binCount)
        values[bin] = 1
        return values
    }
}
