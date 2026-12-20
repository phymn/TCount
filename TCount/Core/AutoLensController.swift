import Foundation

public struct LensHint: Equatable, Sendable {
    public var personCount: Int
    public var smallestHeightFraction: Float
    public var largestHeightFraction: Float
    public var medianDepthMeters: Float?
    public var timestamp: TimeInterval

    public init(
        personCount: Int,
        smallestHeightFraction: Float,
        largestHeightFraction: Float,
        medianDepthMeters: Float?,
        timestamp: TimeInterval
    ) {
        self.personCount = personCount
        self.smallestHeightFraction = smallestHeightFraction
        self.largestHeightFraction = largestHeightFraction
        self.medianDepthMeters = medianDepthMeters
        self.timestamp = timestamp
    }

    public static let empty = LensHint(
        personCount: 0,
        smallestHeightFraction: 0,
        largestHeightFraction: 0,
        medianDepthMeters: nil,
        timestamp: 0
    )
}

public struct LensDecision: Equatable, Sendable {
    public var uiZoom: Float
    public var useARKit: Bool
    public var autoActive: Bool
    public var label: String

    public init(uiZoom: Float, useARKit: Bool, autoActive: Bool, label: String) {
        self.uiZoom = uiZoom
        self.useARKit = useARKit
        self.autoActive = autoActive
        self.label = label
    }
}

/// Chooses 1× LiDAR versus optical zoom for distant people, with hysteresis.
public final class AutoLensController: @unchecked Sendable {
    public var supportedZooms: [Float]
    public var lidarAvailable: Bool
    public private(set) var autoEnabled = true
    public private(set) var manualZoom: Float?
    public private(set) var currentZoom: Float = 1
    public private(set) var usingARKit = true

    private var distantSince: TimeInterval?
    private var closeSince: TimeInterval?
    private var lastSwitch: TimeInterval = -100
    private let zoomInHold: TimeInterval = 3.0
    private let zoomOutHold: TimeInterval = 0.6
    private let cooldown: TimeInterval = 1.2

    public init(supportedZooms: [Float] = [0.5, 1, 2, 5], lidarAvailable: Bool = true) {
        self.supportedZooms = supportedZooms
        self.lidarAvailable = lidarAvailable
    }

    public func setSupportedZooms(_ zooms: [Float]) {
        supportedZooms = zooms
    }

    public func setAutoEnabled(_ enabled: Bool) {
        autoEnabled = enabled
        if enabled { manualZoom = nil }
    }

    /// Manual zoom pauses Auto until the user returns to 1× or taps Auto.
    public func setManualZoom(_ zoom: Float?) {
        manualZoom = zoom
        if let zoom {
            autoEnabled = false
            currentZoom = zoom
            usingARKit = abs(zoom - 1) < 0.05 && lidarAvailable
        }
    }

    public func update(hint: LensHint) -> LensDecision {
        if let manualZoom {
            currentZoom = manualZoom
            usingARKit = abs(manualZoom - 1) < 0.05 && lidarAvailable
            return decision()
        }
        guard autoEnabled else { return decision() }

        // Stay on 1× LiDAR whenever anyone is foreground/midground, or a crowd is present.
        let crowdOrClose = hint.personCount >= 2 || hint.largestHeightFraction >= 0.12
        let distant = hint.personCount == 1
            && hint.largestHeightFraction > 0
            && hint.largestHeightFraction < 0.12
            && !crowdOrClose
        let close = hint.personCount == 0 || crowdOrClose || hint.largestHeightFraction >= 0.12

        if distant {
            if distantSince == nil { distantSince = hint.timestamp }
            closeSince = nil
        } else if close {
            if closeSince == nil { closeSince = hint.timestamp }
            distantSince = nil
        } else {
            distantSince = nil
            closeSince = nil
        }

        let cooled = hint.timestamp - lastSwitch >= cooldown
        if cooled, let distantSince, hint.timestamp - distantSince >= zoomInHold, currentZoom < 1.9 {
            let veryFar = hint.largestHeightFraction < 0.06 || (hint.medianDepthMeters ?? 0) > 8.0
            let target: Float = (veryFar && supportedZooms.contains(where: { $0 >= 4.5 })) ? 5 : 2
            currentZoom = nearestSupported(target)
            usingARKit = false
            lastSwitch = hint.timestamp
            self.distantSince = hint.timestamp
        } else if cooled, let closeSince, hint.timestamp - closeSince >= zoomOutHold, currentZoom > 1.1 {
            currentZoom = 1
            usingARKit = lidarAvailable
            lastSwitch = hint.timestamp
            self.closeSince = hint.timestamp
        }

        return decision()
    }

    public func decision() -> LensDecision {
        let lens: String
        if usingARKit {
            lens = "LiDAR + RGB"
        } else if currentZoom < 0.8 {
            lens = "Ultra Wide"
        } else if currentZoom >= 1.8 {
            lens = "Telephoto"
        } else {
            lens = "Wide"
        }
        let zoomText = String(format: "%.1f×", currentZoom)
        let suffix = autoEnabled && manualZoom == nil ? " (Auto)" : ""
        return LensDecision(
            uiZoom: currentZoom,
            useARKit: usingARKit,
            autoActive: autoEnabled && manualZoom == nil,
            label: "\(lens) · \(zoomText)\(suffix)"
        )
    }

    private func nearestSupported(_ target: Float) -> Float {
        supportedZooms.min(by: { abs($0 - target) < abs($1 - target) }) ?? target
    }
}

public enum DetectionScale {
    /// Map boxes from a downscaled detection buffer back to the full camera buffer.
    public static func mapToFullBuffer(
        _ detections: [Detection],
        fromWidth: Float,
        fromHeight: Float,
        toWidth: Float,
        toHeight: Float
    ) -> [Detection] {
        guard fromWidth > 0, fromHeight > 0 else { return detections }
        if abs(fromWidth - toWidth) < 0.5 && abs(fromHeight - toHeight) < 0.5 { return detections }
        return detections.map { det in
            var copy = det
            copy.box = det.box.scaled(toWidth: toWidth, height: toHeight, fromWidth: fromWidth, fromHeight: fromHeight)
            return copy
        }
    }

    public static func detectionSize(fullWidth: Int, fullHeight: Int, maxSide: Int = 640) -> (width: Int, height: Int) {
        let longest = max(fullWidth, fullHeight)
        guard longest > maxSide else { return (fullWidth, fullHeight) }
        let scale = Float(maxSide) / Float(longest)
        let width = max(2, Int((Float(fullWidth) * scale).rounded()) & ~1)
        let height = max(2, Int((Float(fullHeight) * scale).rounded()) & ~1)
        return (width, height)
    }
}
