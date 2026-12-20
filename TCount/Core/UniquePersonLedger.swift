import Foundation

/// Session ledger of confirmed people. Re-entering the view reuses the same `#ID`.
public final class UniquePersonLedger: @unchecked Sendable {
    public struct Person: Equatable, Sendable {
        public var id: Int
        public var world: Point3?
        public var appearance: [Float]?
        public var lastBox: Box
        public var inView: Bool
        public var lastSeenFrame: Int
    }

    private var people: [Person] = []
    private var nextID = 1
    private var frameIndex = 0
    /// About 8 seconds at 30 fps.
    public var reidentifyWindowFrames = 240

    public init() {}

    public var uniqueCount: Int { people.count }

    public func reset() {
        people.removeAll()
        nextID = 1
        frameIndex = 0
    }

    public func beginFrame() {
        frameIndex += 1
        for i in people.indices { people[i].inView = false }
    }

    /// Assign or reuse a persistent ID for a confirmed visible track.
    @discardableResult
    public func register(
        box: Box,
        world: Point3?,
        appearance: [Float]?,
        existingID: Int?
    ) -> Int {
        if let existingID, let idx = people.firstIndex(where: { $0.id == existingID }) {
            touch(index: idx, box: box, world: world, appearance: appearance)
            return existingID
        }

        if let match = bestMatch(box: box, world: world, appearance: appearance) {
            touch(index: match, box: box, world: world, appearance: appearance)
            return people[match].id
        }

        let id = nextID
        nextID += 1
        people.append(Person(
            id: id,
            world: world,
            appearance: appearance,
            lastBox: box,
            inView: true,
            lastSeenFrame: frameIndex
        ))
        return id
    }

    private func touch(index: Int, box: Box, world: Point3?, appearance: [Float]?) {
        people[index].lastBox = box
        people[index].inView = true
        people[index].lastSeenFrame = frameIndex
        if let world { people[index].world = world }
        if let appearance { people[index].appearance = appearance }
    }

    private func bestMatch(box: Box, world: Point3?, appearance: [Float]?) -> Int? {
        var best: (index: Int, score: Float)?
        for (index, person) in people.enumerated() where !person.inView {
            guard frameIndex - person.lastSeenFrame <= reidentifyWindowFrames else { continue }
            var score: Float = 0
            var votes = 0

            if let world, let other = person.world {
                let d = world.distance(to: other)
                if d < 0.85 {
                    score += 1 - d / 0.85
                    votes += 1
                } else if d > 1.8 {
                    continue
                }
            }

            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            if sim >= 0.72 {
                score += sim
                votes += 1
            }

            let iou = box.iou(person.lastBox)
            let scale = min(box.area, person.lastBox.area) / max(max(box.area, person.lastBox.area), 1)
            let maxSide = max(max(box.width, box.height), max(person.lastBox.width, person.lastBox.height))
            let centerNorm = box.center.distance(to: person.lastBox.center) / max(maxSide, 1)
            if iou >= 0.12 || (centerNorm <= 0.85 && scale >= 0.45) {
                score += max(iou, 1 - centerNorm) * 0.5 + scale * 0.5
                votes += 1
            }

            // World pose is optional. Telephoto and flat scenes re-ID from 2D + clothing.
            let needed: Float = (world != nil && person.world != nil) ? 0.70 : 0.62
            guard votes > 0, score >= needed else { continue }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
