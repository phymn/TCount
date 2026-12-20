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
    /// About 1.5 seconds at 30 fps.
    public var reidentifyWindowFrames = 45
    private var reidentifyEnabled = true

    public init() {}

    public var uniqueCount: Int { people.count }

    public func reset() {
        people.removeAll()
        nextID = 1
        frameIndex = 0
        reidentifyEnabled = true
    }

    /// Scene cuts must not hand an old `#ID` to a new person. Total counted stays.
    public func purgeLostReidentification() {
        reidentifyEnabled = false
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

        if reidentifyEnabled, let match = bestMatch(box: box, world: world, appearance: appearance) {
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
            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            guard sim >= 0.78 else { continue }

            let frameSpan = max(max(box.width, box.height), max(person.lastBox.width, person.lastBox.height))
            let centerNorm = box.center.distance(to: person.lastBox.center) / max(frameSpan, 1)
            let heightRatio = abs(box.height - person.lastBox.height) / max(max(box.height, person.lastBox.height), 1)
            guard centerNorm < 0.10, heightRatio <= 0.35 else { continue }

            let score = sim + (1 - centerNorm)
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
