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
        public var velocity: Point3?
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
            let matchedID = people[match].id
            touch(index: match, box: box, world: world, appearance: appearance)
            DebugLog.event("re-matched #\(matchedID) world=\(Self.format(world))")
            return matchedID
        }

        let id = nextID
        nextID += 1
        if DebugLog.isEnabled {
            DebugLog.event("new #\(id) because \(explainMiss(box: box, world: world, appearance: appearance)) world=\(Self.format(world))")
        }
        people.append(Person(
            id: id,
            world: world,
            appearance: appearance,
            lastBox: box,
            inView: true,
            lastSeenFrame: frameIndex,
            velocity: nil
        ))
        claimedThisFrame.insert(id)
        return id
    }

    private func touch(index: Int, box: Box, world: Point3?, appearance: [Float]?) {
        let previous = people[index]
        let gap = max(1, frameIndex - previous.lastSeenFrame)
        people[index].lastBox = box
        people[index].inView = true
        people[index].lastSeenFrame = frameIndex
        claimedThisFrame.insert(people[index].id)
        if let world {
            if let old = previous.world {
                let dt = Float(gap) / 30
                people[index].velocity = Point3(
                    x: (world.x - old.x) / dt,
                    y: (world.y - old.y) / dt,
                    z: (world.z - old.z) / dt
                )
            }
            people[index].world = world
        }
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

            let dt = Float(max(1, frameIndex - person.lastSeenFrame)) / 30
            // A walker covers ground while the detector or the track is briefly gone.
            // 2.2 m/s plus 0.55 m of LiDAR noise. Appearance still has to agree.
            let limit = 0.55 + 2.2 * min(dt, 60)
            let predicted = predictedWorld(person, dt: dt)
            let distance = world.distance(to: predicted)
            let fromLast = world.distance(to: anchor)
            guard distance <= limit || fromLast <= limit else { continue }

            let score = sim + (1 - distance / max(limit, 0.01))
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }

    private func predictedWorld(_ person: Person, dt: Float) -> Point3 {
        guard let anchor = person.world else { return Point3(x: 0, y: 0, z: 0) }
        guard let velocity = person.velocity else { return anchor }
        let speed = (velocity.x * velocity.x + velocity.y * velocity.y + velocity.z * velocity.z).squareRoot()
        let scale = speed > 2.4 ? 2.4 / speed : 1
        return Point3(
            x: anchor.x + velocity.x * scale * dt,
            y: anchor.y + velocity.y * scale * dt,
            z: anchor.z + velocity.z * scale * dt
        )
    }

    private func explainMiss(box: Box, world: Point3?, appearance: [Float]?) -> String {
        let nearby = people.filter { !$0.inView }.suffix(4)
        if nearby.isEmpty { return "no lost ID to compare" }
        return nearby.map { person in
            let gap = frameIndex - person.lastSeenFrame
            let dt = Float(max(1, gap)) / 30
            let sim = AppearanceHistogram.similarity(appearance, person.appearance)
            if let world, let anchor = person.world {
                let limit = 0.55 + 2.2 * min(dt, 60)
                let dist = world.distance(to: anchor)
                let speed = dist / max(dt, 0.03)
                return String(format: "#%d dist=%.2fm limit=%.2fm speed=%.2fm/s gap=%d frames appearance=%.2f (need dist<=limit and appearance>=0.50)", person.id, dist, limit, speed, gap, sim)
            }
            return String(format: "#%d no world, gap=%d frames appearance=%.2f box dx=%.0f", person.id, gap, sim, abs(box.midX - person.lastBox.midX))
        }.joined(separator: "; ")
    }

    private static func format(_ world: Point3?) -> String {
        guard let world else { return "none" }
        return String(format: "(%.2f, %.2f, %.2f)", world.x, world.y, world.z)
    }
}
