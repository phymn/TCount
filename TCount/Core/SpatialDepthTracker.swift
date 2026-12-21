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
            highScore: Float = 0.35,
            lowScore: Float = 0.18,
            newTrackScore: Float = 0.35,
            matchCost: Float = 0.92,
            secondMatchIoU: Float = 0.20,
            maxMissed: Int = 30,
            minHits: Int = 2,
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
        var confirmedOnce: Bool
        var smoother: AdaptiveBoxSmoother
        var displayBox: Box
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

        // Pass 1: lock stationary people, and any high-IoU appearance anchors, first.
        let anchors = unmatchedTracks.filter { idx in
            let established = tracks[idx].confirmedOnce || tracks[idx].hits >= config.minHits
            return (established && isStationary(tracks[idx]))
                || hasAnchorOverlap(trackIndex: idx, detections: high, detectionIndices: unmatchedHigh)
        }
        let pass1 = associate(
            trackIndices: anchors,
            detections: high,
            detectionIndices: unmatchedHigh,
            maxCost: config.matchCost,
            mode: .stationaryAnchor
        )
        apply(matches: pass1.matches, detections: high)
        let lockedTracks = Set(pass1.matches.map(\.0))
        let lockedDetections = Set(pass1.matches.map(\.1))
        unmatchedTracks.removeAll { lockedTracks.contains($0) }
        unmatchedHigh.removeAll { lockedDetections.contains($0) }

        // Pass 2: remaining moving tracks vs leftover high-score detections.
        let pass2 = associate(
            trackIndices: unmatchedTracks,
            detections: high,
            detectionIndices: unmatchedHigh,
            maxCost: config.matchCost,
            mode: .moving
        )
        apply(matches: pass2.matches, detections: high)
        unmatchedTracks = pass2.unmatchedTracks
        unmatchedHigh = pass2.unmatchedDetections

        // Stage 2: leftover tracks vs low-score detections (occlusion recovery).
        let stillVisible = unmatchedTracks.filter { tracks[$0].missed == 0 || tracks[$0].hits >= config.minHits }
        let stage2 = associate(
            trackIndices: stillVisible,
            detections: low,
            detectionIndices: Array(low.indices),
            maxCost: config.matchCost,
            mode: .moving
        )
        apply(matches: stage2.matches, detections: low)
        let matchedStage2 = Set(stage2.matches.map(\.0))
        unmatchedTracks.removeAll { matchedStage2.contains($0) }

        for idx in unmatchedTracks {
            tracks[idx].missed += 1
            tracks[idx].recent.append(false)
            if tracks[idx].recent.count > 3 { tracks[idx].recent.removeFirst() }
        }

        // New tracks start unconfirmed. Confirmation needs 2 of the last 3 frames.
        for detIdx in unmatchedHigh {
            let det = high[detIdx]
            guard det.score >= config.newTrackScore else { continue }
            var smoother = AdaptiveBoxSmoother()
            smoother.reset(det.box)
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
                uniqueID: nil,
                confirmedOnce: false,
                smoother: smoother,
                displayBox: det.box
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
                box: track.displayBox,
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

    public func dropLostTracks() {
        tracks.removeAll { $0.missed > 0 }
    }

    public func assignUniqueID(trackID: Int, uniqueID: Int) {
        // One displayed `#ID` belongs to at most one live track.
        for i in tracks.indices where tracks[i].uniqueID == uniqueID && tracks[i].id != trackID {
            tracks[i].uniqueID = nil
        }
        if let idx = tracks.firstIndex(where: { $0.id == trackID }) {
            tracks[idx].uniqueID = uniqueID
        }
    }

    private func isConfirmed(_ track: Track) -> Bool {
        if track.confirmedOnce { return true }
        let hits = track.recent.filter { $0 }.count
        return hits >= config.minHits && track.score >= 0.30
    }

    private func apply(matches: [(Int, Int)], detections: [Detection]) {
        for (trackIdx, detIdx) in matches {
            let det = detections[detIdx]
            tracks[trackIdx].filter.update(box: det.box)
            tracks[trackIdx].displayBox = tracks[trackIdx].smoother.update(
                tracks[trackIdx].filter.box,
                speed: tracks[trackIdx].filter.speed
            )
            tracks[trackIdx].score = det.score
            tracks[trackIdx].hits += 1
            tracks[trackIdx].missed = 0
            if isConfirmed(tracks[trackIdx]) { tracks[trackIdx].confirmedOnce = true }
            tracks[trackIdx].recent.append(true)
            if tracks[trackIdx].recent.count > 3 { tracks[trackIdx].recent.removeFirst() }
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

    private enum MatchMode {
        case stationaryAnchor
        case moving
    }

    private func isStationary(_ track: Track) -> Bool {
        track.filter.speed <= max(2.2, 0.055 * max(track.filter.box.height, 1))
    }

    private func hasAnchorOverlap(
        trackIndex: Int,
        detections: [Detection],
        detectionIndices: [Int]
    ) -> Bool {
        let predicted = tracks[trackIndex].filter.box
        for dIdx in detectionIndices {
            let det = detections[dIdx]
            guard predicted.iou(det.box) >= 0.40 else { continue }
            let appearance: Float
            if det.appearance != nil, tracks[trackIndex].appearance != nil {
                appearance = AppearanceHistogram.similarity(det.appearance, tracks[trackIndex].appearance)
            } else {
                appearance = 0.55
            }
            if appearance >= 0.55 { return true }
        }
        return false
    }

    private func associate(
        trackIndices: [Int],
        detections: [Detection],
        detectionIndices: [Int],
        maxCost: Float,
        mode: MatchMode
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
                let dx = abs(predicted.midX - det.box.midX)
                let dy = abs(predicted.midY - det.box.midY)
                let heightRatio = det.box.height / max(predicted.height, 1)
                let scaleOK = heightRatio >= 0.55 && heightRatio <= 1.80
                let closeCenter = dx <= 0.9 * max(predicted.width, 1) && dy <= 0.6 * max(predicted.height, 1)
                if !(iou >= 0.12 || (closeCenter && scaleOK)) { continue }
                let appearance: Float
                let appearanceKnown = det.appearance != nil && tracks[tIdx].appearance != nil
                if appearanceKnown {
                    appearance = AppearanceHistogram.similarity(det.appearance, tracks[tIdx].appearance)
                } else {
                    appearance = 0.5
                }
                if mode == .stationaryAnchor {
                    let overlapOK = iou >= 0.28 || (closeCenter && scaleOK)
                    if !overlapOK { continue }
                    if appearanceKnown && appearance < 0.55 { continue }
                } else if appearanceKnown && appearance < 0.35 {
                    continue
                }
                let centerScore = 1 - min(1, (dx / max(predicted.width, 1) + dy / max(predicted.height, 1)) * 0.5)
                var value = 1 - (0.55 * iou + 0.30 * centerScore + 0.15 * appearance)
                if mode == .moving, !isStationary(tracks[tIdx]) {
                    let moveX = det.box.midX - predicted.midX
                    let moveY = det.box.midY - predicted.midY
                    let dot = tracks[tIdx].filter.velocityX * moveX + tracks[tIdx].filter.velocityY * moveY
                    if dot < 0 {
                        value += 0.22
                    }
                    if appearanceKnown && appearance < 0.55 {
                        value += 0.18
                    }
                }
                if let zd = det.depthMeters, let zt = tracks[tIdx].depthMeters {
                    let dz = abs(zd - zt)
                    if dz > config.depthGateMeters {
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
