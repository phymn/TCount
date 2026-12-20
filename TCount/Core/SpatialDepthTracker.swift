import Foundation

/// ByteTrack-style multi-object tracker with optional depth gating.
/// A track becomes confirmed after 2 of the last 3 frames.
public final class SpatialDepthTracker: @unchecked Sendable {
    public struct Configuration: Equatable, Sendable {
        public var highScore: Float
        public var lowScore: Float
        public var newTrackScore: Float
        public var matchCost: Float
        public var secondMatchIoU: Float
        public var maxMissed: Int
        public var minHits: Int
        public var depthGateMeters: Float

        public init(
            highScore: Float = 0.28,
            lowScore: Float = 0.14,
            newTrackScore: Float = 0.28,
            matchCost: Float = 0.85,
            secondMatchIoU: Float = 0.20,
            maxMissed: Int = 54,
            minHits: Int = 3,
            depthGateMeters: Float = 0.85
        ) {
            self.highScore = highScore
            self.lowScore = lowScore
            self.newTrackScore = newTrackScore
            self.matchCost = matchCost
            self.secondMatchIoU = secondMatchIoU
            self.maxMissed = maxMissed
            self.minHits = minHits
            self.depthGateMeters = depthGateMeters
        }

        public static let immediate = Configuration()
        public static let confirmed = Configuration()
    }

    private struct Track {
        var id: Int
        var filter: KalmanBoxFilter
        var score: Float
        var hits: Int
        var age: Int
        var missed: Int
        var depthMeters: Float?
        var kind: DetectionKind
        var recent: [Bool]
        var appearance: [Float]?
        var world: Point3?
        var uniqueID: Int?
    }

    private let config: Configuration
    private var tracks: [Track] = []
    private var nextID = 1
    private var frameArea: Float = 0
    public private(set) var frameIndex = 0

    public init(configuration: Configuration = .confirmed) {
        self.config = configuration
    }

    public func reset() {
        tracks.removeAll()
        nextID = 1
        frameIndex = 0
    }

    /// Camera-motion compensation in pixel units of the tracking image.
    public func applyCameraShift(dx: Float, dy: Float) {
        for i in tracks.indices {
            tracks[i].filter.shift(dx: dx, dy: dy)
        }
    }

    @discardableResult
    public func update(detections: [Detection], frameWidth: Float = 0, frameHeight: Float = 0) -> [TrackedPerson] {
        frameIndex += 1
        frameArea = max(0, frameWidth * frameHeight)
        for i in tracks.indices {
            tracks[i].filter.predict()
            tracks[i].age += 1
        }

        let usable = detections.filter { $0.isAccepted && $0.score >= config.lowScore }
        let high = usable.filter { $0.score >= config.highScore }
        let low = usable.filter { $0.score < config.highScore }

        var unmatchedTracks = Array(tracks.indices)
        var unmatchedHigh = Array(high.indices)

        // Stage 1: high-score detections vs all live tracks, IoU + depth cost.
        let stage1 = associate(
            trackIndices: unmatchedTracks,
            detections: high,
            detectionIndices: unmatchedHigh,
            maxCost: config.matchCost,
            iouFloor: 0
        )
        apply(matches: stage1.matches, detections: high)
        unmatchedTracks = stage1.unmatchedTracks
        unmatchedHigh = stage1.unmatchedDetections

        // Stage 2: leftover tracks vs low-score detections (occlusion recovery).
        let stillVisible = unmatchedTracks.filter { tracks[$0].missed == 0 || tracks[$0].hits >= config.minHits }
        let stage2 = associate(
            trackIndices: stillVisible,
            detections: low,
            detectionIndices: Array(low.indices),
            maxCost: config.matchCost,
            iouFloor: 0,
            scoreWeighted: false
        )
        apply(matches: stage2.matches, detections: low)
        let matchedStage2 = Set(stage2.matches.map(\.0))
        unmatchedTracks.removeAll { matchedStage2.contains($0) }

        for idx in unmatchedTracks {
            tracks[idx].missed += 1
            tracks[idx].recent.append(false)
            if tracks[idx].recent.count > 5 { tracks[idx].recent.removeFirst() }
        }

        // New tracks start unconfirmed. Confirmation needs 2 of the last 3 frames.
        for detIdx in unmatchedHigh {
            let det = high[detIdx]
            guard det.score >= config.newTrackScore else { continue }
            let track = Track(
                id: nextID,
                filter: KalmanBoxFilter(box: det.box),
                score: det.score,
                hits: 1,
                age: 1,
                missed: 0,
                depthMeters: det.depthMeters,
                kind: det.kind,
                recent: [true],
                appearance: det.appearance,
                world: det.world,
                uniqueID: nil
            )
            nextID += 1
            tracks.append(track)
        }

        tracks.removeAll { $0.missed > config.maxMissed }

        return snapshot()
    }

    public func snapshot() -> [TrackedPerson] {
        tracks.map { track in
            TrackedPerson(
                id: track.id,
                box: track.filter.box,
                score: track.score,
                hits: track.hits,
                age: track.age,
                missed: track.missed,
                depthMeters: track.depthMeters,
                isVisible: track.missed == 0,
                confirmed: isConfirmed(track),
                uniqueID: track.uniqueID,
                appearance: track.appearance,
                world: track.world
            )
        }
    }

    /// Confirmed people visible in the current frame.
    public var visibleCount: Int {
        tracks.filter { $0.missed == 0 && isConfirmed($0) }.count
    }

    public func assignUniqueID(trackID: Int, uniqueID: Int) {
        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            tracks[idx].uniqueID = uniqueID
        }
    }

    private func isConfirmed(_ track: Track) -> Bool {
        let hits = track.recent.filter { $0 }.count
        if hits >= config.minHits { return true }
        // Two consecutive solid detections confirm without waiting for a third frame.
        if track.recent.count >= 2,
           track.recent.suffix(2).allSatisfy({ $0 }),
           track.score >= 0.55 {
            return true
        }
        return false
    }

    private func apply(matches: [(Int, Int)], detections: [Detection]) {
        for (trackIdx, detIdx) in matches {
            let det = detections[detIdx]
            tracks[trackIdx].filter.update(box: det.box)
            tracks[trackIdx].score = det.score
            tracks[trackIdx].hits += 1
            tracks[trackIdx].missed = 0
            tracks[trackIdx].recent.append(true)
            if tracks[trackIdx].recent.count > 5 { tracks[trackIdx].recent.removeFirst() }
            if let appearance = det.appearance { tracks[trackIdx].appearance = appearance }
            if let world = det.world { tracks[trackIdx].world = world }
            if let z = det.depthMeters {
                if let prev = tracks[trackIdx].depthMeters {
                    tracks[trackIdx].depthMeters = prev * 0.6 + z * 0.4
                } else {
                    tracks[trackIdx].depthMeters = z
                }
            }
        }
    }

    private func associate(
        trackIndices: [Int],
        detections: [Detection],
        detectionIndices: [Int],
        maxCost: Float,
        iouFloor: Float,
        scoreWeighted: Bool = true
    ) -> (matches: [(Int, Int)], unmatchedTracks: [Int], unmatchedDetections: [Int]) {
        guard !trackIndices.isEmpty, !detectionIndices.isEmpty else {
            return ([], trackIndices, detectionIndices)
        }
        var cost = Array(
            repeating: Array(repeating: Float(1_000), count: detectionIndices.count),
            count: trackIndices.count
        )
        for (r, tIdx) in trackIndices.enumerated() {
            let predicted = tracks[tIdx].filter.box
            for (c, dIdx) in detectionIndices.enumerated() {
                let det = detections[dIdx]
                let iou = predicted.iou(det.box)
                let maxSide = max(max(predicted.width, predicted.height), max(det.box.width, det.box.height))
                let centerNorm = predicted.center.distance(to: det.box.center) / max(maxSide, 1)
                var worldClose = false
                if let dw = det.world, let tw = tracks[tIdx].world, dw.distance(to: tw) < 0.75 {
                    worldClose = true
                }
                // Handheld pans drop IoU even when the same person is still there.
                if iou < iouFloor && centerNorm > 0.55 && !worldClose { continue }
                // Geometric cost only. Score must not veto a solid overlap.
                var value = 1 - iou
                if iou < 0.30 {
                    value = min(value, centerNorm)
                }
                if worldClose, let dw = det.world, let tw = tracks[tIdx].world {
                    let worldCost = min(0.55, dw.distance(to: tw) / 0.75 * 0.55)
                    value = min(value, worldCost)
                }
                if let zd = det.depthMeters, let zt = tracks[tIdx].depthMeters {
                    let dz = abs(zd - zt)
                    if dz > config.depthGateMeters && !worldClose {
                        continue
                    }
                    value += 0.08 * min(1, dz / config.depthGateMeters)
                }
                cost[r][c] = value
            }
        }
        let pairs = HungarianAssigner.assign(cost: cost, maxCost: maxCost)
        var matchedT = Set<Int>()
        var matchedD = Set<Int>()
        var matches: [(Int, Int)] = []
        for (r, c) in pairs {
            let tIdx = trackIndices[r]
            let dLocal = detectionIndices[c]
            matches.append((tIdx, dLocal))
            matchedT.insert(tIdx)
            matchedD.insert(dLocal)
        }
        let unmatchedTracks = trackIndices.filter { !matchedT.contains($0) }
        let unmatchedDetections = detectionIndices.filter { !matchedD.contains($0) }
        return (matches, unmatchedTracks, unmatchedDetections)
    }
}
