import Foundation

/// Axis-aligned box in pixel coordinates (origin top-left).
public struct Box: Equatable, Sendable, Hashable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var midX: Float { x + width * 0.5 }
    public var midY: Float { y + height * 0.5 }
    public var maxX: Float { x + width }
    public var maxY: Float { y + height }
    public var area: Float { max(0, width) * max(0, height) }
    public var minSide: Float { min(width, height) }

    public var center: Point2 { Point2(x: midX, y: midY) }

    public func iou(_ other: Box) -> Float {
        let ix1 = max(x, other.x)
        let iy1 = max(y, other.y)
        let ix2 = min(maxX, other.maxX)
        let iy2 = min(maxY, other.maxY)
        let iw = max(0, ix2 - ix1)
        let ih = max(0, iy2 - iy1)
        let inter = iw * ih
        let union = area + other.area - inter
        return union > 0 ? inter / union : 0
    }

    public func intersectionOverMin(_ other: Box) -> Float {
        let ix1 = max(x, other.x)
        let iy1 = max(y, other.y)
        let ix2 = min(maxX, other.maxX)
        let iy2 = min(maxY, other.maxY)
        let inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
        let denom = min(area, other.area)
        return denom > 0 ? inter / denom : 0
    }

    public func clamped(width imageWidth: Float, height imageHeight: Float) -> Box {
        let x1 = min(max(0, x), imageWidth)
        let y1 = min(max(0, y), imageHeight)
        let x2 = min(max(0, maxX), imageWidth)
        let y2 = min(max(0, maxY), imageHeight)
        return Box(x: x1, y: y1, width: max(0, x2 - x1), height: max(0, y2 - y1))
    }

    public func scaled(toWidth width: Float, height: Float, fromWidth srcW: Float, fromHeight srcH: Float) -> Box {
        let sx = srcW > 0 ? width / srcW : 1
        let sy = srcH > 0 ? height / srcH : 1
        return Box(x: x * sx, y: y * sy, width: self.width * sx, height: self.height * sy)
    }

    /// Upper ~28% of a person box, used as a head/shoulder proxy when a dedicated head box is absent.
    public var headRegion: Box {
        Box(x: x + width * 0.2, y: y, width: width * 0.6, height: max(4, height * 0.28))
    }
}

public struct Point2: Equatable, Sendable, Hashable {
    public var x: Float
    public var y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }

    public func distance(to other: Point2) -> Float {
        let dx = x - other.x
        let dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

public enum DetectionKind: String, Sendable, Equatable {
    case person
    case head
}

public enum DetectionSource: String, Sendable, Equatable {
    case fullBody
    case upperBody
    case pose
    case coreML
    case rectangle

    public var isRectangle: Bool {
        self == .fullBody || self == .upperBody || self == .coreML || self == .rectangle
    }
}

public struct Point3: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var z: Float

    public init(x: Float, y: Float, z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }

    public func distance(to other: Point3) -> Float {
        let dx = x - other.x
        let dy = y - other.y
        let dz = z - other.z
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }
}

/// Column-major 4×4 camera transform, matching ARKit's `simd_float4x4`.
public struct CameraPose: Equatable, Sendable {
    public var matrix: [Float]

    public init(matrix: [Float]) {
        self.matrix = matrix.count == 16 ? matrix : CameraPose.identity.matrix
    }

    public static let identity = CameraPose(matrix: [
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1
    ])
}

/// One RGB (and optionally depth-verified) observation on a single frame.
public struct Detection: Equatable, Sendable {
    public var box: Box
    public var score: Float
    public var kind: DetectionKind
    public var depthMeters: Float?
    public var metricWidth: Float?
    public var metricHeight: Float?
    public var depthStdDev: Float?
    public var meanConfidence: Float?
    public var isPlanar: Bool
    public var rejectedReason: String?
    public var source: DetectionSource
    public var appearance: [Float]?
    public var world: Point3?
    /// Mean interior luminance in 0...1, when the camera buffer was sampled.
    public var interiorLumaMean: Float?
    /// Variance of interior luminance. Near-zero marks a flat shadow.
    public var interiorLumaVariance: Float?

    public init(
        box: Box,
        score: Float,
        kind: DetectionKind = .person,
        depthMeters: Float? = nil,
        metricWidth: Float? = nil,
        metricHeight: Float? = nil,
        depthStdDev: Float? = nil,
        meanConfidence: Float? = nil,
        isPlanar: Bool = false,
        rejectedReason: String? = nil,
        source: DetectionSource = .rectangle,
        appearance: [Float]? = nil,
        world: Point3? = nil,
        interiorLumaMean: Float? = nil,
        interiorLumaVariance: Float? = nil
    ) {
        self.box = box
        self.score = score
        self.kind = kind
        self.depthMeters = depthMeters
        self.metricWidth = metricWidth
        self.metricHeight = metricHeight
        self.depthStdDev = depthStdDev
        self.meanConfidence = meanConfidence
        self.isPlanar = isPlanar
        self.rejectedReason = rejectedReason
        self.source = source
        self.appearance = appearance
        self.world = world
        self.interiorLumaMean = interiorLumaMean
        self.interiorLumaVariance = interiorLumaVariance
    }

    public var isAccepted: Bool { rejectedReason == nil && !isPlanar }
}

public struct TrackedPerson: Equatable, Sendable {
    public var id: Int
    public var box: Box
    public var score: Float
    public var hits: Int
    public var age: Int
    public var missed: Int
    public var depthMeters: Float?
    public var isVisible: Bool
    public var confirmed: Bool
    public var uniqueID: Int?
    public var appearance: [Float]?
    public var world: Point3?

    public init(
        id: Int,
        box: Box,
        score: Float,
        hits: Int,
        age: Int,
        missed: Int,
        depthMeters: Float?,
        isVisible: Bool,
        confirmed: Bool = false,
        uniqueID: Int? = nil,
        appearance: [Float]? = nil,
        world: Point3? = nil
    ) {
        self.id = id
        self.box = box
        self.score = score
        self.hits = hits
        self.age = age
        self.missed = missed
        self.depthMeters = depthMeters
        self.isVisible = isVisible
        self.confirmed = confirmed
        self.uniqueID = uniqueID
        self.appearance = appearance
        self.world = world
    }
}

public struct CountedOverlay: Equatable, Sendable {
    public var uniqueID: Int
    public var box: Box

    public init(uniqueID: Int, box: Box) {
        self.uniqueID = uniqueID
        self.box = box
    }
}

public struct CameraIntrinsics: Equatable, Sendable {
    public var fx: Float
    public var fy: Float
    public var cx: Float
    public var cy: Float
    public var imageWidth: Int
    public var imageHeight: Int

    public init(fx: Float, fy: Float, cx: Float, cy: Float, imageWidth: Int, imageHeight: Int) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    public func scaled(toWidth width: Int, height: Int) -> CameraIntrinsics {
        let sx = imageWidth > 0 ? Float(width) / Float(imageWidth) : 1
        let sy = imageHeight > 0 ? Float(height) / Float(imageHeight) : 1
        return CameraIntrinsics(
            fx: fx * sx,
            fy: fy * sy,
            cx: cx * sx,
            cy: cy * sy,
            imageWidth: width,
            imageHeight: height
        )
    }
}

/// Dense depth in meters, row-major. Confidence is optional ARKit-style 0/1/2.
public struct DepthMap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var meters: [Float]
    public var confidence: [UInt8]?

    public init(width: Int, height: Int, meters: [Float], confidence: [UInt8]? = nil) {
        self.width = width
        self.height = height
        self.meters = meters
        self.confidence = confidence
    }

    public var isValid: Bool {
        width > 0 && height > 0 && meters.count == width * height
    }

    public func value(x: Int, y: Int) -> Float? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let z = meters[y * width + x]
        return z.isFinite && z > 0.05 ? z : nil
    }

    public func confidenceValue(x: Int, y: Int) -> UInt8 {
        guard let confidence, x >= 0, y >= 0, x < width, y < height else { return 2 }
        return confidence[y * width + x]
    }
}

public enum CountMode: String, Sendable, Equatable {
    case discrete
    case blended
    case density
}

public struct HeadcountSnapshot: Equatable, Sendable {
    /// Hero number: unique people counted since Reset.
    public var displayedCount: Int
    public var uniqueCount: Int
    public var inViewCount: Int
    /// Internal smoothed occupancy; never shown as a range.
    public var smoothedCount: Float
    public var trackerCount: Int
    public var densityCount: Int
    public var mode: CountMode
    public var lidarUsed: Bool
    public var acceptedDetections: Int
    public var rejectedDetections: Int
    public var overlays: [CountedOverlay]
    public var bufferWidth: Int
    public var bufferHeight: Int

    public init(
        displayedCount: Int,
        uniqueCount: Int = 0,
        inViewCount: Int = 0,
        smoothedCount: Float,
        trackerCount: Int,
        densityCount: Int,
        mode: CountMode,
        lidarUsed: Bool,
        acceptedDetections: Int,
        rejectedDetections: Int,
        overlays: [CountedOverlay] = [],
        bufferWidth: Int = 0,
        bufferHeight: Int = 0
    ) {
        self.displayedCount = displayedCount
        self.uniqueCount = uniqueCount
        self.inViewCount = inViewCount
        self.smoothedCount = smoothedCount
        self.trackerCount = trackerCount
        self.densityCount = densityCount
        self.mode = mode
        self.lidarUsed = lidarUsed
        self.acceptedDetections = acceptedDetections
        self.rejectedDetections = rejectedDetections
        self.overlays = overlays
        self.bufferWidth = bufferWidth
        self.bufferHeight = bufferHeight
    }

    public static let zero = HeadcountSnapshot(
        displayedCount: 0,
        uniqueCount: 0,
        inViewCount: 0,
        smoothedCount: 0,
        trackerCount: 0,
        densityCount: 0,
        mode: .discrete,
        lidarUsed: false,
        acceptedDetections: 0,
        rejectedDetections: 0
    )
}

@inlinable
public func clampf(_ value: Float, _ lo: Float, _ hi: Float) -> Float {
    min(max(value, lo), hi)
}
