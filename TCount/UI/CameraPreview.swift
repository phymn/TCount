import SwiftUI
import ARKit
import AVFoundation
import SceneKit

struct CameraPreview: UIViewRepresentable {
    let session: ARSession
    let captureSession: AVCaptureSession
    let usingARKit: Bool

    func makeUIView(context: Context) -> PreviewContainer {
        let view = PreviewContainer()
        view.arView.session = session
        view.previewLayer.session = captureSession
        view.previewLayer.videoGravity = .resizeAspectFill
        view.showARKit(usingARKit)
        return view
    }

    func updateUIView(_ uiView: PreviewContainer, context: Context) {
        if uiView.arView.session !== session {
            uiView.arView.session = session
        }
        if uiView.previewLayer.session !== captureSession {
            uiView.previewLayer.session = captureSession
        }
        uiView.showARKit(usingARKit)
    }
}

final class PreviewContainer: UIView {
    let arView = ARSCNView(frame: .zero)
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        arView.automaticallyUpdatesLighting = false
        arView.scene = SCNScene()
        arView.backgroundColor = .black
        arView.isUserInteractionEnabled = false
        previewLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(previewLayer)
        addSubview(arView)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        arView.frame = bounds
        previewLayer.frame = bounds
        if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    func showARKit(_ show: Bool) {
        arView.isHidden = !show
        previewLayer.isHidden = show
    }
}
