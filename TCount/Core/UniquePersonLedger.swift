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
    /// About 2.5 seconds at 30 fps, used when no ARKit world point is available.
    public var reidentifyWindowFrames = 75
    /// 60 seconds at 30 fps. ARKit world anchors survive a camera pan.
    public var worldReidentifyWindowFrames = 1_800
    private var claimedThisFrame: Set<Int> = []

    public init() {}

    public var uniqueCount: Int { people.count }

    public func reset() {
        people.removeAll()
        nextID = 1
        frameIndex = 0
        claimedThisFrame = []
    }

    /// Scene cuts expire 2D-only lost IDs. ARKit world anchors stay until Reset.
    public func purgeLostReidentification() {
        // Call after beginFrame(), before this frame's register() calls.
        for i in people.indices where !people[i].inView && people[i].world == nil {
            people[i].lastSeenFrame = -10_000
        }
    }

    public func beginFrame() {
        frameIndex += 1
        claimedThisFrame.removeAll(keepingCapacity: true)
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
        if let existingID, !claimedThisFrame.contains(existingID),
           let idx = people.firstIndex(where: { $0.id == existingID }) {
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
        claimedThisFrame.insert(id)
        return id
    }

    private func touch(index: Int, box: Box, world: Point3?, appearance: [Float]?) {
        people[index].lastBox = box
        people[index].inView = true
        people[index].lastSeenFrame = frameIndex
        claimedThisFrame.insert(people[index].id)
        if let world { people[index].world = world }
        if let appearance { people[index].appearance = appearance }
    }

    private func bestMatch(box: Box, world: Point3?, appearance: [Float]?) -> Int? {
        if let world, let match = bestWorldMatch(box: box, world: world, appearance: appearance) {
            return match
        }
        // A detection with a world point should not fall back to pixel proximity after a pan.
        if world != nil { return nil }

        var best: (index: Int, score: Float)?
        for (index, person) in people.enumerated() where !person.inView {
            guard frameIndex - person.lastSeenFrame <= reidentifyWindowFrames else { continue }
            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            guard sim >= 0.58 else { continue }

            let dx = abs(box.midX - person.lastBox.midX)
            let dy = abs(box.midY - person.lastBox.midY)
            let span = max(box.width, person.lastBox.width)
            guard dx <= 1.6 * span, dy <= 1.6 * max(box.height, person.lastBox.height) else { continue }

            let proximity = 1 - min(1, dx / max(1.6 * span, 1))
            let score = sim + proximity
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }

    private func bestWorldMatch(box: Box, world: Point3, appearance: [Float]?) -> Int? {
        var best: (index: Int, score: Float)?
        for (index, person) in people.enumerated() where !person.inView {
            guard let anchor = person.world else { continue }
            guard frameIndex - person.lastSeenFrame <= worldReidentifyWindowFrames else { continue }

            let heightRatio = box.height / max(person.lastBox.height, 1)
            guard heightRatio >= 0.55 && heightRatio <= 1.80 else { continue }

            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            if appearance != nil, person.appearance != nil {
                guard sim >= 0.50 else { continue }
            }

            let vertical = abs(world.y - anchor.y)
            let limit: Float
            let distance: Float
            if vertical <= 0.25 {
                let dx = world.x - anchor.x
                let dz = world.z - anchor.z
                distance = (dx * dx + dz * dz).squareRoot()
                limit = 0.35
            } else {
                distance = world.distance(to: anchor)
                limit = 0.45
            }
            guard distance <= limit else { continue }

            let score = sim + (1 - distance / max(limit, 0.01))
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
