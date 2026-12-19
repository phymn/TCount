import Foundation

/// End-to-end occupancy counter. Smoothing and density blending stay internal;
/// the HUD reads `displayedCount` only.
public final class HeadcountEngine: @unchecked Sendable {
    public struct Configuration: Equatable, Sendable {
        public var emaAlpha: Float
        public var crowdEnter: Float
        public var crowdExit: Float

        public init(emaAlpha: Float = 0.38, crowdEnter: Float = 0.30, crowdExit: Float = 0.18) {
            self.emaAlpha = emaAlpha
            self.crowdEnter = crowdEnter
            self.crowdExit = crowdExit
        }
    }

    private let tracker: SpatialDepthTracker
    private let config: Configuration
    private var smoothed: Float = 0
    private var lastDisplayed = 0
    private var crowded = false
    public private(set) var lastSnapshot = HeadcountSnapshot.zero

    public init(
        tracker: SpatialDepthTracker = SpatialDepthTracker(),
        configuration: Configuration = Configuration()
    ) {
        self.tracker = tracker
        self.config = configuration
    }

    public func reset() {
        tracker.reset()
        smoothed = 0
        lastDisplayed = 0
        crowded = false
        lastSnapshot = .zero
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
        lidarEnabled: Bool
    ) -> HeadcountSnapshot {
        var fused = detections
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
            fused = DepthFusion.splitOverlapping(
                detections: fused,
                rgbWidth: rgbWidth,
                rgbHeight: rgbHeight,
                depth: depth
            )
            density = DensityEstimator.estimate(
                depth: depth,
                rgbWidth: rgbWidth,
                rgbHeight: rgbHeight,
                intrinsics: intrinsics,
                detections: fused
            )
        } else {
            fused = DepthFusion.suppressDuplicates(fused.filter(\.isAccepted))
        }

        let accepted = fused.filter(\.isAccepted)
        let rejected = fused.count - accepted.count
        _ = tracker.update(detections: accepted)
        let trackerCount = tracker.visibleCount

        let overlap = DensityEstimator.crowdingScore(accepted)
        if crowded {
            crowded = overlap >= config.crowdExit || density.crowded
        } else {
            crowded = overlap >= config.crowdEnter || density.crowded
        }

        let mode: CountMode
        let raw: Float
        if lidarUsed && crowded {
            if trackerCount == 0 {
                mode = .density
                raw = Float(density.count)
            } else {
                mode = .blended
                raw = Float(trackerCount) * 0.42 + Float(max(density.count, trackerCount)) * 0.58
            }
        } else {
            mode = .discrete
            raw = Float(trackerCount)
        }

        if tracker.frameIndex <= 1 {
            smoothed = raw
        } else {
            smoothed = smoothed * (1 - config.emaAlpha) + raw * config.emaAlpha
        }

        // Immediate registration: a newly visible person can raise the integer on this frame.
        var displayed = Int(smoothed.rounded())
        if raw > Float(lastDisplayed) + 0.51 {
            displayed = max(displayed, Int(raw.rounded()))
        }
        displayed = max(0, displayed)
        lastDisplayed = displayed

        let snap = HeadcountSnapshot(
            displayedCount: displayed,
            smoothedCount: smoothed,
            trackerCount: trackerCount,
            densityCount: density.count,
            mode: mode,
            lidarUsed: lidarUsed,
            acceptedDetections: accepted.count,
            rejectedDetections: rejected
        )
        lastSnapshot = snap
        return snap
    }

    public var tracks: [TrackedPerson] { tracker.snapshot() }
}
