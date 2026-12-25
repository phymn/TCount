import Foundation
import CoreVideo
#if canImport(TCountCore)
import TCountCore
#endif

/// Asynchronous double-buffered pipeline. Capture callbacks only enqueue; they never wait on inference.
final class FramePipeline: @unchecked Sendable {
    struct Output {
        var snapshot: HeadcountSnapshot
        var lighting: LightingStats
        var fps: Double
        var lensHint: LensHint
        var orientation: ImageOrientation
        var computeLabel: String
        var inferenceMs: Double
        var displayTransform: NormalizedDisplayTransform?
    }

    var onOutput: ((Output) -> Void)?

    private let detector = PersonDetector()
    private let engine = HeadcountEngine()
    private let metal = MetalPreprocessor()
    private let processQueue = DispatchQueue(label: "com.phymn.tcount.lidar.pipeline", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: CapturedFrame?
    private var busy = false
    private var lidarEnabled = false
    private var lastTimestamp: TimeInterval = 0
    private var fpsEMA: Double = 0
    private var thermalSkip = 0
    private var backendPolicy = ComputeBackendPolicy()

    var usesCustomCoreML: Bool { detector.usesCustomCoreML }
    var metalAvailable: Bool { metal != nil }

    var isBusy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return busy
    }

    func setLiDAREnabled(_ enabled: Bool) {
        processQueue.async { [weak self] in
            self?.lidarEnabled = enabled
        }
    }

    func reset() {
        processQueue.async { [weak self] in
            self?.engine.reset()
        }
    }

    /// Called from ARKit / AVFoundation queues. Keeps only the newest frame (double-buffer drop).
    func enqueue(_ frame: CapturedFrame) {
        lock.lock()
        latest = frame
        let shouldStart = !busy
        if shouldStart { busy = true }
        lock.unlock()
        if shouldStart {
            processQueue.async { [weak self] in
                self?.drain()
            }
        }
    }

    private static func lensHint(
        from tracks: [TrackedPerson],
        bufferWidth: Int,
        bufferHeight: Int,
        orientation: ImageOrientation,
        timestamp: TimeInterval
    ) -> LensHint {
        let visible = tracks.filter { $0.confirmed && $0.isVisible }
        guard !visible.isEmpty else {
            return LensHint(personCount: 0, smallestHeightFraction: 0, largestHeightFraction: 0, medianDepthMeters: nil, timestamp: timestamp)
        }
        let fractions: [Float] = visible.map { track in
            switch orientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                // Portrait height runs along the landscape buffer's width.
                return track.box.width / Float(max(bufferWidth, 1))
            default:
                return track.box.height / Float(max(bufferHeight, 1))
            }
        }
        let depths = visible.compactMap(\.depthMeters).sorted()
        return LensHint(
            personCount: visible.count,
            smallestHeightFraction: fractions.min() ?? 0,
            largestHeightFraction: fractions.max() ?? 0,
            medianDepthMeters: depths.isEmpty ? nil : depths[depths.count / 2],
            timestamp: timestamp
        )
    }

    private func drain() {
        while true {
            lock.lock()
            let frame = latest
            latest = nil
            if frame == nil {
                busy = false
                lock.unlock()
                return
            }
            lock.unlock()
            if let frame {
                process(frame)
            }
        }
    }

    private func process(_ frame: CapturedFrame) {
        thermalSkip += 1
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious, thermalSkip % 2 == 0 { return }
        if thermal == .critical, thermalSkip % 3 != 0 { return }

        let fullW = CVPixelBufferGetWidth(frame.pixelBuffer)
        let fullH = CVPixelBufferGetHeight(frame.pixelBuffer)
        let analysis = PixelBufferLuma.analyze(frame.pixelBuffer, previousMeans: metal?.recentMeans() ?? [])
        let detectBuffer = metal?.prepareDetectionBuffer(pixelBuffer: frame.pixelBuffer, stats: analysis.stats) ?? frame.pixelBuffer
        // PersonDetector maps Vision boxes into the detection buffer; scale them
        // back to the full camera buffer so depth and the overlay share one frame.
        let inferStart = CFAbsoluteTimeGetCurrent()
        var detections = detector.detect(pixelBuffer: detectBuffer, orientation: frame.orientation)
        let inferMs = (CFAbsoluteTimeGetCurrent() - inferStart) * 1000
        detections = PixelBufferAppearance.attach(to: detections, buffer: detectBuffer)
        detections = DetectionScale.mapToFullBuffer(
            detections,
            fromWidth: Float(CVPixelBufferGetWidth(detectBuffer)),
            fromHeight: Float(CVPixelBufferGetHeight(detectBuffer)),
            toWidth: Float(fullW),
            toHeight: Float(fullH)
        )

        let snapshot = engine.update(
            detections: detections,
            rgbWidth: fullW,
            rgbHeight: fullH,
            depth: lidarEnabled ? frame.depth : nil,
            intrinsics: frame.intrinsics,
            lidarEnabled: lidarEnabled,
            cameraPose: frame.cameraPose
        )

        var fps = fpsEMA
        if lastTimestamp > 0 {
            let dt = max(1e-3, frame.timestamp - lastTimestamp)
            let inst = 1.0 / dt
            fpsEMA = fpsEMA == 0 ? inst : fpsEMA * 0.85 + inst * 0.15
            fps = fpsEMA
        }
        lastTimestamp = frame.timestamp
        if DebugLog.isEnabled, Int(fpsEMA) != Int(fps) || thermalSkip % 60 == 0 {
            DebugLog.event(String(format: "fps %.0f inference %.0f ms lidar %@", fps, inferMs, lidarEnabled ? "on" : "off"))
        }

        if detector.usesCustomCoreML, !detector.lastInferenceFailed {
            let next = backendPolicy.record(latencyMs: inferMs, fps: fps)
            if next != detector.computeBackend {
                detector.reload(backend: next)
            }
        }

        let orientation = ImageOrientation(rawValue: frame.orientation.rawValue) ?? .right
        let output = Output(
            snapshot: snapshot,
            lighting: analysis.stats,
            fps: fps,
            lensHint: Self.lensHint(from: engine.tracks, bufferWidth: fullW, bufferHeight: fullH, orientation: orientation, timestamp: frame.timestamp),
            orientation: orientation,
            computeLabel: detector.usesCustomCoreML ? backendPolicy.statusLabel : "Vision",
            inferenceMs: inferMs,
            displayTransform: frame.displayTransform
        )
        onOutput?(output)
    }
}
