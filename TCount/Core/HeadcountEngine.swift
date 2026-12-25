import Foundation

/// Session counter. The hero number is unique people since Reset.
/// In-view count is confirmed tracks only.
public final class HeadcountEngine: @unchecked Sendable {
    public struct Configuration: Equatable, Sendable {
        public var crowdTracks: Int
        public var crowdOverlap: Float

        public init(crowdTracks: Int = 8, crowdOverlap: Float = 0.35) {
            self.crowdTracks = crowdTracks
            self.crowdOverlap = crowdOverlap
        }
    }

    private let tracker: SpatialDepthTracker
    private let ledger = UniquePersonLedger()
    private let config: Configuration
    public private(set) var lastSnapshot = HeadcountSnapshot.zero
    private var densityFrame = 0
    private var cachedDensity = DensityEstimate.empty
    private var sceneAnchorIDs: Set<Int> = []
    private var sceneCutStreak = 0
    private var sceneCutPending = false
    public private(set) var densityEstimateRuns = 0

    public init(
        tracker: SpatialDepthTracker = SpatialDepthTracker(),
        configuration: Configuration = Configuration()
    ) {
        self.tracker = tracker
        self.config = configuration
    }

    public func reset() {
        tracker.reset()
        ledger.reset()
        lastSnapshot = .zero
        densityFrame = 0
        cachedDensity = .empty
        sceneAnchorIDs = []
        sceneCutStreak = 0
        sceneCutPending = false
        densityEstimateRuns = 0
    }

    public func applyCameraShift(dx: Float, dy: Float) {
        tracker.applyCameraShift(dx: dx, dy: dy)
    }

    @discardableResult
    public func update(
        detections: [Detection],
        rgbWidth: Int,
        rgbHeight: Int,
        depth: DepthMap?,
        intrinsics: CameraIntrinsics?,
        lidarEnabled: Bool,
        cameraPose: CameraPose? = nil
    ) -> HeadcountSnapshot {
        let sized = detections.filter { det in
            guard det.isAccepted else { return false }
            let frameHeight = Float(max(rgbWidth, rgbHeight))
            let personHeight = rgbWidth >= rgbHeight ? det.box.width : det.box.height
            // Keep distant people down to about 3.5% of the portrait frame height.
            return personHeight / max(frameHeight, 1) >= 0.035
        }
        var fused = DepthFusion.mergeOverlappingPeople(sized)
        var density = DensityEstimate.empty
        let lidarUsed = lidarEnabled && depth?.isValid == true && intrinsics != nil

        if lidarUsed, let depth, let intrinsics {
            fused = DepthFusion.fuse(
                detections: fused,
                rgbWidth: rgbWidth,
                rgbHeight: rgbHeight,
                depth: depth,
                intrinsics: intrinsics
            )
            fused = attachWorld(
                fused,
                rgbWidth: rgbWidth,
                rgbHeight: rgbHeight,
                intrinsics: intrinsics,
                pose: cameraPose ?? .identity
            )
            fused = DepthFusion.mergeOverlappingPeople(fused.filter(\.isAccepted))
            // Sparse rooms keep one box per person. Split only in a dense crowd.
            if fused.filter(\.isAccepted).count >= config.crowdTracks {
                fused = DepthFusion.splitOverlapping(
                    detections: fused,
                    rgbWidth: rgbWidth,
                    rgbHeight: rgbHeight,
                    depth: depth
                )
                densityFrame += 1
                if densityFrame == 1 || densityFrame % 6 == 0 {
                    densityEstimateRuns += 1
                    cachedDensity = DensityEstimator.estimate(
                        depth: depth,
                        rgbWidth: rgbWidth,
                        rgbHeight: rgbHeight,
                        intrinsics: intrinsics,
                        detections: fused
                    )
                }
                density = cachedDensity
            }
        }

        let beforeShadow = fused
        fused = ShadowRejectionFilter.apply(
            detections: fused,
            rgbWidth: rgbWidth,
            rgbHeight: rgbHeight,
            depth: lidarUsed ? depth : nil
        )
        if DebugLog.isEnabled {
            for (before, after) in zip(beforeShadow, fused) where before.isAccepted && !after.isAccepted {
                DebugLog.event(String(
                    format: "shadow reject score=%.2f depth=%@ reason=%@",
                    before.score,
                    before.depthMeters.map { String(format: "%.2fm", $0) } ?? "none",
                    after.rejectedReason ?? "shadow-or-reflection"
                ))
            }
        }
        let accepted = fused.filter(\.isAccepted)
        let rejected = max(0, detections.count - accepted.count)
        _ = tracker.update(
            detections: accepted,
            frameWidth: Float(rgbWidth),
            frameHeight: Float(rgbHeight)
        )

        let snapshotTracks = tracker.snapshot()
        let matchedVisible = Set(snapshotTracks.filter { $0.confirmed && $0.missed == 0 }.map(\.id))
        if sceneAnchorIDs.count >= 3 {
            let lost = sceneAnchorIDs.subtracting(matchedVisible).count
            if Float(lost) / Float(sceneAnchorIDs.count) >= 0.75 {
                sceneCutStreak += 1
            } else {
                sceneCutStreak = 0
                sceneAnchorIDs = matchedVisible
            }
            if sceneCutStreak >= 3 {
                tracker.dropLostTracks()
                sceneCutStreak = 0
                sceneAnchorIDs = matchedVisible
                sceneCutPending = true
            }
        } else {
            sceneCutStreak = 0
            if matchedVisible.count >= 3 {
                sceneAnchorIDs = matchedVisible
            }
        }

        ledger.beginFrame()
        if sceneCutPending {
            // beginFrame marks everyone unseen, so this expires only people who left.
            ledger.purgeLostReidentification()
            sceneCutPending = false
        }
        var overlays: [CountedOverlay] = []
        var emitted: Set<Int> = []
        // Draw only tracks matched in the last 2 frames. Older coasts stay alive but invisible.
        for track in snapshotTracks where track.confirmed && track.missed <= 2 {
            let uniqueID = ledger.register(
                box: track.box,
                world: track.world,
                appearance: track.appearance,
                existingID: track.uniqueID
            )
            guard uniqueID > 0, emitted.insert(uniqueID).inserted else { continue }
            if track.uniqueID == nil {
                DebugLog.event("count now \(ledger.uniqueCount) after #\(uniqueID)")
            }
            tracker.assignUniqueID(trackID: track.id, uniqueID: uniqueID)
            overlays.append(CountedOverlay(uniqueID: uniqueID, box: track.box))
        }
        assert(Set(overlays.map(\.uniqueID)).count == overlays.count)

        let confirmedVisible = min(overlays.count, ledger.uniqueCount)
        let overlap = DensityEstimator.crowdingScore(accepted)
        let dense = lidarUsed
            && confirmedVisible >= config.crowdTracks
            && overlap >= config.crowdOverlap
        let mode: CountMode = dense ? .blended : .discrete

        let snap = HeadcountSnapshot(
            displayedCount: ledger.uniqueCount,
            uniqueCount: ledger.uniqueCount,
            inViewCount: min(confirmedVisible, ledger.uniqueCount),
            smoothedCount: Float(confirmedVisible),
            trackerCount: confirmedVisible,
            densityCount: density.count,
            mode: mode,
            lidarUsed: lidarUsed,
            acceptedDetections: accepted.count,
            rejectedDetections: rejected,
            overlays: overlays.sorted { $0.uniqueID < $1.uniqueID },
            bufferWidth: rgbWidth,
            bufferHeight: rgbHeight
        )
        lastSnapshot = snap
        return snap
    }

    public var tracks: [TrackedPerson] { tracker.snapshot() }

    private func attachWorld(
        _ detections: [Detection],
        rgbWidth: Int,
        rgbHeight: Int,
        intrinsics: CameraIntrinsics,
        pose: CameraPose
    ) -> [Detection] {
        let scaled = intrinsics.scaled(toWidth: rgbWidth, height: rgbHeight)
        return detections.map { det in
            var out = det
            if let depth = det.depthMeters {
                out.world = WorldUnproject.worldPoint(
                    pixelX: det.box.midX,
                    pixelY: det.box.midY,
                    depthMeters: depth,
                    intrinsics: scaled,
                    pose: pose
                )
            }
            return out
        }
    }
}
