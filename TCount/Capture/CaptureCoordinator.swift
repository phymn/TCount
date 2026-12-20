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
}

/// Owns ARKit (LiDAR when available) and an RGB-only AVFoundation fallback.
final class CaptureCoordinator: NSObject, ObservableObject, ARSessionDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var lidarSupported = false
    @Published var lidarEnabled = false
    @Published private(set) var usingARKit = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var statusText = "Starting camera…"

    let session = ARSession()
    var onFrame: ((CapturedFrame) -> Void)?

    private let rgbSession = AVCaptureSession()
    private let rgbQueue = DispatchQueue(label: "com.phymn.tcount.lidar.rgb")
    private var rgbConfigured = false

    override init() {
        super.init()
        session.delegate = self
        lidarSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        lidarEnabled = lidarSupported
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
            self?.rgbSession.stopRunning()
        }
    }

    func setLiDAREnabled(_ enabled: Bool) {
        lidarEnabled = enabled && lidarSupported
        if usingARKit {
            startARKit()
        }
        statusText = statusLine()
    }

    private func startAuthorized() {
        if ARWorldTrackingConfiguration.isSupported {
            startARKit()
        } else {
            startRGBFallback()
        }
    }

    private func startARKit() {
        rgbQueue.async { [weak self] in self?.rgbSession.stopRunning() }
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
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
        usingARKit = true
        statusText = statusLine()
    }

    private func startRGBFallback() {
        usingARKit = false
        lidarEnabled = false
        rgbQueue.async { [weak self] in
            guard let self else { return }
            if !self.rgbConfigured { self.configureRGB() }
            if !self.rgbSession.isRunning { self.rgbSession.startRunning() }
        }
        statusText = "RGB camera · LiDAR unavailable"
    }

    private func configureRGB() {
        rgbSession.beginConfiguration()
        rgbSession.sessionPreset = .hd1280x720
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              rgbSession.canAddInput(input) else {
            rgbSession.commitConfiguration()
            return
        }
        rgbSession.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: rgbQueue)
        if rgbSession.canAddOutput(output) { rgbSession.addOutput(output) }
        rgbSession.commitConfiguration()
        rgbConfigured = true
    }

    private static func pose(from transform: simd_float4x4) -> CameraPose {
        CameraPose(matrix: [
            transform.columns.0.x, transform.columns.0.y, transform.columns.0.z, transform.columns.0.w,
            transform.columns.1.x, transform.columns.1.y, transform.columns.1.z, transform.columns.1.w,
            transform.columns.2.x, transform.columns.2.y, transform.columns.2.z, transform.columns.2.w,
            transform.columns.3.x, transform.columns.3.y, transform.columns.3.z, transform.columns.3.w
        ])
    }

    private func statusLine() -> String {
        if lidarEnabled { return "LiDAR + RGB fusion" }
        if lidarSupported { return "RGB only · LiDAR off" }
        return "RGB only · this device has no LiDAR"
    }

    // MARK: ARSessionDelegate — copy buffers, never process on the capture queue.

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let buffer = frame.capturedImage
        let depth = lidarEnabled ? DepthSampler.depthMap(from: frame, smoothed: true) : nil
        let intrinsics = DepthSampler.intrinsics(from: frame)
        let captured = CapturedFrame(
            pixelBuffer: buffer,
            depth: depth,
            intrinsics: intrinsics,
            timestamp: frame.timestamp,
            orientation: .right,
            cameraPose: Self.pose(from: frame.camera.transform)
        )
        onFrame?(captured)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.statusText = "ARKit failed, switching to RGB camera"
            self?.startRGBFallback()
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let captured = CapturedFrame(
            pixelBuffer: buffer,
            depth: nil,
            intrinsics: nil,
            timestamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds,
            orientation: .right,
            cameraPose: nil
        )
        onFrame?(captured)
    }
}
