import SwiftUI
import ARKit
import SceneKit

struct ARCameraView: UIViewRepresentable {
    @Binding var projectedPoint: CGPoint
    @Binding var isInFrontOfCamera: Bool
    var recenterTrigger: Int
    var isPinned: Bool
    var cameraActive: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> ARSCNView {
        let arView = ARSCNView(frame: .zero)
        arView.automaticallyUpdatesLighting = false
        arView.session.delegate = context.coordinator
        arView.rendersContinuously = true

        let config = ARWorldTrackingConfiguration()
        config.planeDetection = []
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])

        context.coordinator.arView = arView
        return arView
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastRecenter != recenterTrigger {
            context.coordinator.lastRecenter = recenterTrigger
            context.coordinator.recenterAnchor()
        }
    }

    class Coordinator: NSObject, ARSessionDelegate {
        var parent: ARCameraView
        weak var arView: ARSCNView?
        var anchorPosition: simd_float3?
        var lastRecenter: Int = 0

        init(_ parent: ARCameraView) {
            self.parent = parent
        }

        func recenterAnchor() {
            guard let arView = arView,
                  let frame = arView.session.currentFrame else { return }
            let t = frame.camera.transform
            let forward = -simd_float3(t.columns.2.x, t.columns.2.y, t.columns.2.z)
            let camPos = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            anchorPosition = camPos + simd_normalize(forward) * 1.1
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard let arView = arView else { return }
            if anchorPosition == nil { recenterAnchor() }
            guard parent.isPinned, let worldPos = anchorPosition else {
                DispatchQueue.main.async {
                    self.parent.isInFrontOfCamera = true
                    self.parent.projectedPoint = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
                }
                return
            }

            let t = frame.camera.transform
            let camPos = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            let camForward = -simd_float3(t.columns.2.x, t.columns.2.y, t.columns.2.z)
            let inFront = simd_dot(camForward, worldPos - camPos) > 0.1
            let proj = arView.projectPoint(SCNVector3(worldPos.x, worldPos.y, worldPos.z))

            DispatchQueue.main.async {
                self.parent.isInFrontOfCamera = inFront
                self.parent.projectedPoint = CGPoint(x: CGFloat(proj.x), y: CGFloat(proj.y))
            }
        }
    }
}
