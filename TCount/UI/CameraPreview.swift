import SwiftUI
import ARKit
import SceneKit

struct CameraPreview: UIViewRepresentable {
    let session: ARSession
    let usingARKit: Bool

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.automaticallyUpdatesLighting = false
        view.scene = SCNScene()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        if uiView.session !== session {
            uiView.session = session
        }
        uiView.isHidden = !usingARKit
    }
}
