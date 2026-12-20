import Foundation
import Combine
import SwiftUI
#if canImport(TCountCore)
import TCountCore
#endif

@MainActor
final class AppModel: ObservableObject {
    @Published var displayedCount = 0
    @Published var inViewCount = 0
    @Published var overlays: [CountedOverlay] = []
    @Published var bufferWidth = 0
    @Published var bufferHeight = 0
    @Published var lidarEnabled = false
    @Published var lidarSupported = false
    @Published var statusText = "Starting camera…"
    @Published var computeLabel = "ANE"
    @Published var permissionDenied = false
    @Published var fps: Double = 0
    @Published var inferenceMs: Double = 0
    @Published var usingARKit = false
    @Published var uiZoom: Float = 1
    @Published var autoLens = true
    @Published var supportedZooms: [Float] = [1]
    @Published var previewOrientation: ImageOrientation = .right
    @Published var displayTransform: NormalizedDisplayTransform?
    private var pinchBaseZoom: Float = 1
    private var pinching = false

    let capture = CaptureCoordinator()
    private let pipeline = FramePipeline()
    private var cancellables = Set<AnyCancellable>()

    init() {
        lidarSupported = capture.lidarSupported
        lidarEnabled = capture.lidarEnabled
        pipeline.setLiDAREnabled(capture.lidarEnabled)

        capture.$lidarSupported.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.lidarSupported = value
        }.store(in: &cancellables)
        capture.$lidarEnabled.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.lidarEnabled = value
            self?.pipeline.setLiDAREnabled(value)
        }.store(in: &cancellables)
        capture.$statusText.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.statusText = value
        }.store(in: &cancellables)
        capture.$permissionDenied.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.permissionDenied = value
        }.store(in: &cancellables)
        capture.$usingARKit.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.usingARKit = value
        }.store(in: &cancellables)
        capture.$uiZoom.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.uiZoom = value
        }.store(in: &cancellables)
        capture.$autoLens.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.autoLens = value
        }.store(in: &cancellables)
        capture.$supportedZooms.receive(on: DispatchQueue.main).sink { [weak self] value in
            self?.supportedZooms = value
        }.store(in: &cancellables)

        capture.isPipelineBusy = { [weak self] in
            self?.pipeline.isBusy ?? false
        }
        capture.onFrame = { [weak self] frame in
            self?.pipeline.enqueue(frame)
        }
        pipeline.onOutput = { [weak self] output in
            DispatchQueue.main.async {
                self?.displayedCount = output.snapshot.uniqueCount
                self?.inViewCount = output.snapshot.inViewCount
                self?.overlays = output.snapshot.overlays
                self?.bufferWidth = output.snapshot.bufferWidth
                self?.bufferHeight = output.snapshot.bufferHeight
                self?.previewOrientation = output.orientation
                self?.displayTransform = output.displayTransform
                self?.fps = output.fps
                self?.inferenceMs = output.inferenceMs
                self?.computeLabel = output.computeLabel
                self?.capture.considerAutoLens(output.lensHint)
            }
        }
    }

    func start() {
        capture.start()
    }

    func updateViewport(_ size: CGSize) {
        capture.setViewportSize(size)
    }

    func stop() {
        capture.stop()
    }

    func toggleLiDAR(_ enabled: Bool) {
        capture.setLiDAREnabled(enabled)
        pipeline.setLiDAREnabled(enabled && capture.lidarSupported)
    }

    func selectZoom(_ zoom: Float) {
        capture.setManualZoom(zoom)
    }

    func selectAutoLens() {
        capture.setAutoLens(true)
    }

    func pinchChanged(_ scale: CGFloat) {
        if !pinching {
            pinchBaseZoom = uiZoom
            pinching = true
        }
        capture.setManualZoom(pinchBaseZoom * Float(scale))
    }

    func pinchEnded() {
        pinching = false
        pinchBaseZoom = uiZoom
    }

    func resetCount() {
        pipeline.reset()
        displayedCount = 0
        inViewCount = 0
        overlays = []
    }
}
