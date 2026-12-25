import Foundation
import ARKit
import AVFoundation
import Combine
import CoreVideo
import UIKit
#if canImport(TCountCore)
import TCountCore
#endif

struct CapturedFrame {
    var pixelBuffer: CVPixelBuffer
    var depth: DepthMap?
    var intrinsics: CameraIntrinsics?
    var timestamp: TimeInterval
    var orientation: CGImagePropertyOrientation
    var cameraPose: CameraPose?
    var displayTransform: NormalizedDisplayTransform?
    var sourceWidth: Int
    var sourceHeight: Int
}

/// Owns ARKit (LiDAR when available) and an AVFoundation multi-camera session for zoom.
final class CaptureCoordinator: NSObject, ObservableObject, ARSessionDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var lidarSupported = false
    @Published var lidarEnabled = false
    @Published private(set) var usingARKit = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var statusText = "Starting camera…"
    @Published private(set) var uiZoom: Float = 1
    @Published private(set) var autoLens = true
    @Published private(set) var supportedZooms: [Float] = [1]

    let session = ARSession()
    let captureSession = AVCaptureSession()
    var onFrame: ((CapturedFrame) -> Void)?

    private let rgbQueue = DispatchQueue(label: "com.phymn.tcount.lidar.rgb")
    private let arQueue = DispatchQueue(label: "com.phymn.tcount.lidar.ar", qos: .userInitiated)
    private var viewportSize = CGSize(width: 390, height: 844)
    var isPipelineBusy: (() -> Bool)?
    private var rgbConfigured = false
    private var videoDevice: AVCaptureDevice?
    private var wideDeviceZoom: Float = 1
    private let lens = AutoLensController()

    override init() {
        super.init()
        session.delegate = self
        session.delegateQueue = arQueue
        lidarSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        lidarEnabled = lidarSupported
        lens.lidarAvailable = lidarSupported
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startAuthorized()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startAuthorized() }
                    else {
                        self?.permissionDenied = true
                        self?.statusText = "Camera access is required to count people."
                    }
                }
            }
        default:
            permissionDenied = true
            statusText = "Camera access is required to count people."
        }
    }

    func stop() {
        session.pause()
        rgbQueue.async { [weak self] in
            self?.captureSession.stopRunning()
        }
    }

    func setLiDAREnabled(_ enabled: Bool) {
        lidarEnabled = enabled && lidarSupported
        lens.lidarAvailable = lidarEnabled
        if lidarEnabled && abs(uiZoom - 1) < 0.05 {
            startARKit(reset: false)
        } else if usingARKit {
            startARKit(reset: false)
        }
        publishStatus()
    }

    func setAutoLens(_ enabled: Bool) {
        lens.setAutoEnabled(enabled)
        autoLens = enabled
        if enabled {
            apply(lens.decision())
        }
        publishStatus()
    }

    func setManualZoom(_ zoom: Float) {
        let clamped = min(max(zoom, supportedZooms.first ?? 0.5), min(supportedZooms.last ?? 10, 10))
        if abs(clamped - 1) < 0.05 {
            lens.setAutoEnabled(true)
            autoLens = true
            lens.setManualZoom(nil)
            apply(LensDecision(uiZoom: 1, useARKit: lidarEnabled, autoActive: true, label: ""))
        } else {
            lens.setManualZoom(clamped)
            autoLens = false
            apply(lens.decision())
        }
        publishStatus()
    }

    func considerAutoLens(_ hint: LensHint) {
        guard autoLens else { return }
        let decision = lens.update(hint: hint)
        if abs(decision.uiZoom - uiZoom) > 0.05 || decision.useARKit != usingARKit {
            apply(decision)
        } else {
            publishStatus()
        }
    }

    private func startAuthorized() {
        configureRGBIfNeeded()
        refreshSupportedZooms()
        if ARWorldTrackingConfiguration.isSupported && lidarEnabled {
            startARKit(reset: true)
        } else if ARWorldTrackingConfiguration.isSupported {
            startARKit(reset: true)
        } else {
            startRGB(uiZoom: 1)
        }
    }

    private func apply(_ decision: LensDecision) {
        uiZoom = decision.uiZoom
        if decision.useARKit && ARWorldTrackingConfiguration.isSupported {
            startARKit(reset: false)
        } else {
            startRGB(uiZoom: decision.uiZoom)
        }
        publishStatus()
    }

    private func startARKit(reset: Bool) {
        rgbQueue.async { [weak self] in self?.captureSession.stopRunning() }
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        if lidarEnabled, ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            var semantics: ARConfiguration.FrameSemantics = [.sceneDepth]
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                semantics.insert(.smoothedSceneDepth)
            }
            config.frameSemantics = semantics
        } else {
            config.frameSemantics = []
        }
        let options: ARSession.RunOptions = reset ? [.resetTracking, .removeExistingAnchors] : []
        session.run(config, options: options)
        usingARKit = true
        uiZoom = 1
        DebugLog.event("camera ARKit zoom 1.0x")
    }

    private func startRGB(uiZoom zoom: Float) {
        session.pause()
        usingARKit = false
        uiZoom = zoom
        rgbQueue.async { [weak self] in
            guard let self else { return }
            self.configureRGBIfNeeded()
            self.applyDeviceZoom(uiZoom: zoom)
            if !self.captureSession.isRunning { self.captureSession.startRunning() }
        }
    }

    private func configureRGBIfNeeded() {
        guard !rgbConfigured else { return }
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1280x720
        let device = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device,
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addInput(input)
        videoDevice = device
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: rgbQueue)
        if captureSession.canAddOutput(output) { captureSession.addOutput(output) }
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        captureSession.commitConfiguration()
        rgbConfigured = true
        refreshSupportedZooms()
    }

    private func refreshSupportedZooms() {
        guard let device = videoDevice else {
            supportedZooms = [1]
            lens.setSupportedZooms([1])
            return
        }
        let minZ = Float(device.minAvailableVideoZoomFactor)
        let maxZ = min(Float(device.maxAvailableVideoZoomFactor), 10 * wideZoomFactor(for: device))
        wideDeviceZoom = wideZoomFactor(for: device)
        var zooms: [Float] = []
        for candidate: Float in [0.5, 1, 2, 5] {
            // UI 1× maps to the wide lens. UI 0.5× maps to the ultra-wide minimum when present.
            let mapped = deviceZoomForUI(candidate, device: device)
            if mapped + 0.01 >= minZ && mapped - 0.01 <= maxZ {
                zooms.append(candidate)
            }
        }
        if zooms.isEmpty { zooms = [1] }
        supportedZooms = zooms
        lens.setSupportedZooms(zooms)
    }

    private func wideZoomFactor(for device: AVCaptureDevice) -> Float {
        if let first = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            return Float(truncating: first)
        }
        return 1
    }

    private func deviceZoomForUI(_ uiZoom: Float, device: AVCaptureDevice) -> Float {
        let wide = wideZoomFactor(for: device)
        // Virtual triple cameras report 1.0 at ultra-wide and `wide` at the 1× lens.
        return uiZoom * wide
    }

    private func applyDeviceZoom(uiZoom: Float) {
        guard let device = videoDevice else { return }
        let target = CGFloat(deviceZoomForUI(uiZoom, device: device))
        let clamped = min(max(target, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, 10 * CGFloat(wideDeviceZoom)))
        do {
            try device.lockForConfiguration()
            device.ramp(toVideoZoomFactor: clamped, withRate: 4)
            device.unlockForConfiguration()
        } catch {
            // Zoom is best-effort; counting continues at the current lens.
        }
    }

    private func publishStatus() {
        let decision = lens.decision()
        statusText = decision.label
    }

    private static func trackingLabel(_ state: ARCamera.TrackingState) -> String {
        switch state {
        case .normal: return "normal"
        case .notAvailable: return "not available"
        case .limited(let reason):
            switch reason {
            case .initializing: return "limited initializing"
            case .excessiveMotion: return "limited excessive motion"
            case .insufficientFeatures: return "limited insufficient features"
            case .relocalizing: return "limited relocalizing"
            @unknown default: return "limited"
            }
        }
    }

    private static func pose(from transform: simd_float4x4) -> CameraPose {
        CameraPose(matrix: [
            transform.columns.0.x, transform.columns.0.y, transform.columns.0.z, transform.columns.0.w,
            transform.columns.1.x, transform.columns.1.y, transform.columns.1.z, transform.columns.1.w,
            transform.columns.2.x, transform.columns.2.y, transform.columns.2.z, transform.columns.2.w,
            transform.columns.3.x, transform.columns.3.y, transform.columns.3.z, transform.columns.3.w
        ])
    }

    func setViewportSize(_ size: CGSize) {
        arQueue.async { [weak self] in
            self?.viewportSize = size
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard usingARKit else { return }
        // Drop immediately while inference is busy. Never retain ARFrame buffers
        // across the async pipeline: ARKit's camera pool is only a few frames.
        if isPipelineBusy?() == true { return }
        guard let owned = PixelBufferCopy.copy(frame.capturedImage) else { return }
        let transform = frame.displayTransform(for: .portrait, viewportSize: viewportSize)
        let captured = CapturedFrame(
            pixelBuffer: owned,
            depth: lidarEnabled ? DepthSampler.depthMap(from: frame, smoothed: true) : nil,
            intrinsics: DepthSampler.intrinsics(from: frame),
            timestamp: frame.timestamp,
            orientation: .right,
            cameraPose: Self.pose(from: frame.camera.transform),
            displayTransform: NormalizedDisplayTransform(
                a: Float(transform.a),
                b: Float(transform.b),
                c: Float(transform.c),
                d: Float(transform.d),
                tx: Float(transform.tx),
                ty: Float(transform.ty)
            ),
            sourceWidth: CVPixelBufferGetWidth(frame.capturedImage),
            sourceHeight: CVPixelBufferGetHeight(frame.capturedImage)
        )
        onFrame?(captured)
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DebugLog.event("ARKit tracking \(Self.trackingLabel(camera.trackingState))")
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DebugLog.event("ARKit failed: \(error.localizedDescription)")
        DispatchQueue.main.async { [weak self] in
            self?.statusText = "ARKit failed, switching to RGB camera"
            self?.startRGB(uiZoom: 1)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard !usingARKit, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // A landscape buffer still needs the portrait rotation. A buffer that the
        // capture connection already rotated is upright and must stay `.up`.
        let landscape = CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer)
        let captured = CapturedFrame(
            pixelBuffer: buffer,
            depth: nil,
            intrinsics: nil,
            timestamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds,
            orientation: landscape ? .right : .up,
            cameraPose: nil,
            displayTransform: nil,
            sourceWidth: CVPixelBufferGetWidth(buffer),
            sourceHeight: CVPixelBufferGetHeight(buffer)
        )
        onFrame?(captured)
    }
}
