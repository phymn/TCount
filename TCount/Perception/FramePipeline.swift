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

    var usesCustomCoreML: Bool { detector.usesCustomCoreML }
    var metalAvailable: Bool { metal != nil }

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

        let analysis = PixelBufferLuma.analyze(frame.pixelBuffer, previousMeans: metal?.recentMeans() ?? [])
        var working = frame.pixelBuffer
        if let metal {
            working = metal.enhance(pixelBuffer: frame.pixelBuffer, stats: analysis.stats)
        }

        // PersonDetector maps Vision's oriented boxes back into this buffer's pixel space,
        // which is the same landscape frame as ARKit depth and camera intrinsics.
        var detections = detector.detect(pixelBuffer: working, orientation: frame.orientation)
        detections = PixelBufferAppearance.attach(to: detections, buffer: working)

        let snapshot = engine.update(
            detections: detections,
            rgbWidth: CVPixelBufferGetWidth(working),
            rgbHeight: CVPixelBufferGetHeight(working),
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

        let output = Output(snapshot: snapshot, lighting: analysis.stats, fps: fps)
        onOutput?(output)
    }
}
