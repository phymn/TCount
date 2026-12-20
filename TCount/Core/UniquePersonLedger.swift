import Foundation

/// Session ledger of confirmed people. Re-entering the view reuses the same `#ID`.
public final class UniquePersonLedger: @unchecked Sendable {
    public struct Person: Equatable, Sendable {
        public var id: Int
        public var world: Point3?
        public var appearance: [Float]?
        public var lastBox: Box
        public var inView: Bool
    }

    private var people: [Person] = []
    private var nextID = 1

    public init() {}

    public var uniqueCount: Int { people.count }

    public func reset() {
        people.removeAll()
        nextID = 1
    }

    public func beginFrame() {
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
            people[idx].lastBox = box
            people[idx].inView = true
            if let world { people[idx].world = world }
            if let appearance { people[idx].appearance = appearance }
            return existingID
        }

        if let match = bestMatch(box: box, world: world, appearance: appearance) {
            people[match].lastBox = box
            people[match].inView = true
            if let world { people[match].world = world }
            if let appearance { people[match].appearance = appearance }
            return people[match].id
        }

        let id = nextID
        nextID += 1
        people.append(Person(id: id, world: world, appearance: appearance, lastBox: box, inView: true))
        return id
    }

    private func bestMatch(box: Box, world: Point3?, appearance: [Float]?) -> Int? {
        var best: (index: Int, score: Float)?
        for (index, person) in people.enumerated() where !person.inView {
            var score: Float = 0
            var votes = 0
            if let world, let other = person.world {
                let d = world.distance(to: other)
                if d < 0.55 {
                    score += 1 - d / 0.55
                    votes += 1
                } else if d > 1.4 {
                    continue
                }
            }
            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            if sim >= 0.82 {
                score += sim
                votes += 1
            }
            let iou = box.iou(person.lastBox)
            if iou >= 0.25 {
                score += iou
                votes += 1
            }
            guard votes > 0, score >= 0.82 else { continue }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
