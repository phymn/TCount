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
    @Published var permissionDenied = false
    @Published var fps: Double = 0
    @Published var usingARKit = false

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
                self?.fps = output.fps
            }
        }
    }

    func start() {
        capture.start()
    }

    func stop() {
        capture.stop()
    }

    func toggleLiDAR(_ enabled: Bool) {
        capture.setLiDAREnabled(enabled)
        pipeline.setLiDAREnabled(enabled && capture.lidarSupported)
        pipeline.reset()
        displayedCount = 0
        inViewCount = 0
        overlays = []
    }

    func resetCount() {
        pipeline.reset()
        displayedCount = 0
        inViewCount = 0
        overlays = []
    }
}
