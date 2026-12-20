import SwiftUI
#if canImport(TCountCore)
import TCountCore
#endif

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                CameraPreview(
                    session: model.capture.session,
                    captureSession: model.capture.captureSession,
                    usingARKit: model.usingARKit
                )
                .ignoresSafeArea()
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            model.pinchChanged(scale)
                        }
                        .onEnded { _ in
                            model.pinchEnded()
                        }
                )

                PersonBoxOverlay(
                    overlays: model.overlays,
                    bufferWidth: model.bufferWidth,
                    bufferHeight: model.bufferHeight,
                    viewport: geo.size,
                    orientation: model.previewOrientation,
                    displayTransform: model.displayTransform
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)

                LinearGradient(
                    colors: [Color.black.opacity(0.72), Color.black.opacity(0.05), Color.black.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    header
                    Spacer()
                    countBlock
                    Spacer()
                    zoomPills
                    footer
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 18)

                if model.permissionDenied {
                    permissionCard
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.updateViewport(geo.size)
            model.start()
        }
        .onChange(of: geo.size) { _, size in
            model.updateViewport(size)
        }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TCount Version LiDAR")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("\(model.statusText) · \(model.computeLabel) · \(Int(model.fps.rounded())) fps · \(Int(model.inferenceMs.rounded())) ms")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
            }
            Spacer()
            lidarToggle
        }
    }

    private var lidarToggle: some View {
        Toggle(isOn: Binding(
            get: { model.lidarEnabled },
            set: { model.toggleLiDAR($0) }
        )) {
            Text("LiDAR")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        }
        .toggleStyle(.switch)
        .tint(Color(red: 0.20, green: 0.84, blue: 0.55))
        .disabled(!model.lidarSupported)
        .opacity(model.lidarSupported ? 1 : 0.45)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var countBlock: some View {
        VStack(spacing: 8) {
            Text("\(model.displayedCount)")
                .font(.system(size: 108, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.4)
                .lineLimit(1)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
            Text("total counted")
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
            Text("\(model.inViewCount) in view now")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.86))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Total counted \(model.displayedCount), \(model.inViewCount) in view now")
    }

    private var zoomPills: some View {
        HStack(spacing: 8) {
            zoomButton(title: "Auto", selected: model.autoLens) {
                model.selectAutoLens()
            }
            ForEach(model.supportedZooms, id: \.self) { zoom in
                zoomButton(
                    title: zoom == 0.5 ? "0.5×" : String(format: zoom == floor(zoom) ? "%.0f×" : "%.1f×", zoom),
                    selected: !model.autoLens && abs(model.uiZoom - zoom) < 0.05
                ) {
                    model.selectZoom(zoom)
                }
            }
        }
        .padding(.bottom, 10)
    }

    private func zoomButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(selected ? Color.white : Color.white.opacity(0.16), in: Capsule())
        }
    }

    private var footer: some View {
        HStack {
            Button("Reset") { model.resetCount() }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            Text("On-device · no photos saved")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    private var permissionCard: some View {
        VStack(spacing: 12) {
            Text("Camera access needed")
                .font(.headline)
            Text("TCount Version LiDAR counts people on this iPhone. Frames stay on device and are never stored.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(32)
    }
}

private struct PersonBoxOverlay: View {
    let overlays: [CountedOverlay]
    let bufferWidth: Int
    let bufferHeight: Int
    let viewport: CGSize
    let orientation: ImageOrientation
    let displayTransform: NormalizedDisplayTransform?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(overlays, id: \.uniqueID) { item in
                let rect: Box
                if let displayTransform {
                    rect = DisplayProjection.viewportRect(
                        bufferBox: item.box,
                        bufferWidth: Float(max(bufferWidth, 1)),
                        bufferHeight: Float(max(bufferHeight, 1)),
                        viewportWidth: Float(viewport.width),
                        viewportHeight: Float(viewport.height),
                        transform: displayTransform
                    )
                } else {
                    rect = OverlayProjection.viewportRect(
                        bufferBox: item.box,
                        bufferWidth: Float(max(bufferWidth, 1)),
                        bufferHeight: Float(max(bufferHeight, 1)),
                        viewportWidth: Float(viewport.width),
                        viewportHeight: Float(viewport.height),
                        orientation: orientation
                    )
                }
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(red: 0.20, green: 0.84, blue: 0.55), lineWidth: 2)
                    .frame(width: CGFloat(rect.width), height: CGFloat(rect.height))
                    .overlay(alignment: .topLeading) {
                        Text("#\(item.uniqueID)")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.20, green: 0.84, blue: 0.55), in: Capsule())
                            .offset(x: 6, y: 6)
                    }
                    .offset(x: CGFloat(rect.x), y: CGFloat(rect.y))
            }
        }
        .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
    }
}
