import SwiftUI
import ARKit
import SceneKit

struct SpatialPose {
    var center: CGPoint = CGPoint(x: 420, y: 200)
    var scale: CGFloat = 1.0
    var yawDegrees: Double = 0.0
    var pitchDegrees: Double = 0.0
    var inFront: Bool = true
}

struct ARCameraView: UIViewRepresentable {
    @Binding var pose: SpatialPose
    var recenterTrigger: Int
    var isPinned: Bool
    var baseWidth: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> ARSCNView {
        let arView = ARSCNView(frame: .zero)
        arView.automaticallyUpdatesLighting = false
        arView.rendersContinuously = true
        arView.session.delegate = context.coordinator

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

        var anchorPos: simd_float3?
        var anchorForward: simd_float3 = simd_float3(0, 0, -1)
        var anchorRight: simd_float3 = simd_float3(1, 0, 0)
        var anchorUp: simd_float3 = simd_float3(0, 1, 0)
        var lastRecenter: Int = 0
        private let screenPhysicalWidthMeters: Float = 0.92

        // Smooth EMA filter state
        private var smoothedCenter: CGPoint?
        private var smoothedScale: CGFloat = 1.0
        private var smoothedYaw: Double = 0.0
        private var smoothedPitch: Double = 0.0

        init(_ parent: ARCameraView) {
            self.parent = parent
        }

        func recenterAnchor() {
            guard let frame = arView?.session.currentFrame else { return }
            let t = frame.camera.transform
            let camPos = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            let forward = simd_normalize(-simd_float3(t.columns.2.x, t.columns.2.y, t.columns.2.z))

            // Keep window upright with gravity (world Y up) so it feels glued to the wall
            let worldUp = simd_float3(0, 1, 0)
            let flatForward = simd_length(simd_float3(forward.x, 0, forward.z)) > 0.05
                ? simd_normalize(simd_float3(forward.x, 0, forward.z))
                : forward
            anchorForward = flatForward
            anchorRight = simd_normalize(simd_cross(flatForward, worldUp))
            anchorUp = worldUp
            anchorPos = camPos + forward * 1.18
            smoothedCenter = nil
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard let arView = arView, arView.bounds.width > 10 else { return }
            if anchorPos == nil { recenterAnchor() }

            guard parent.isPinned, let pos = anchorPos else {
                let c = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY - 8)
                DispatchQueue.main.async {
                    self.parent.pose = SpatialPose(center: c, scale: 1.0, yawDegrees: 0, pitchDegrees: 0, inFront: true)
                }
                return
            }

            let t = frame.camera.transform
            let camPos = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            let camForward = simd_normalize(-simd_float3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
            let toAnchor = pos - camPos
            let dist = max(0.35, simd_length(toAnchor))
            let inFront = simd_dot(camForward, toAnchor) > 0.15

            let pCenter = arView.projectPoint(SCNVector3(pos.x, pos.y, pos.z))
            let left3D = pos - anchorRight * (screenPhysicalWidthMeters * 0.5)
            let right3D = pos + anchorRight * (screenPhysicalWidthMeters * 0.5)
            let pLeft = arView.projectPoint(SCNVector3(left3D.x, left3D.y, left3D.z))
            let pRight = arView.projectPoint(SCNVector3(right3D.x, right3D.y, right3D.z))

            let pixelWidth = hypot(CGFloat(pRight.x - pLeft.x), CGFloat(pRight.y - pLeft.y))
            let rawScale = min(1.55, max(0.45, pixelWidth / max(1, parent.baseWidth)))

            // Compute 3D perspective angle between camera view direction and anchor normal
            let dirToCam = simd_normalize(camPos - pos)
            let yawRad = asin(max(-0.85, min(0.85, simd_dot(dirToCam, anchorRight))))
            let pitchRad = asin(max(-0.7, min(0.7, simd_dot(dirToCam, anchorUp))))
            let rawYaw = Double(yawRad) * 180.0 / .pi * -0.92
            let rawPitch = Double(pitchRad) * 180.0 / .pi * 0.72

            let rawCenter = CGPoint(x: CGFloat(pCenter.x), y: CGFloat(pCenter.y))
            let alpha: CGFloat = 0.28 // Smooth low-pass filter to kill micro-jitter

            let c: CGPoint
            if let prev = smoothedCenter {
                c = CGPoint(
                    x: prev.x + (rawCenter.x - prev.x) * alpha,
                    y: prev.y + (rawCenter.y - prev.y) * alpha
                )
            } else {
                c = rawCenter
            }
            smoothedCenter = c
            smoothedScale += (rawScale - smoothedScale) * alpha
            smoothedYaw += (rawYaw - smoothedYaw) * Double(alpha)
            smoothedPitch += (rawPitch - smoothedPitch) * Double(alpha)

            let finalPose = SpatialPose(
                center: c,
                scale: smoothedScale,
                yawDegrees: smoothedYaw,
                pitchDegrees: smoothedPitch,
                inFront: inFront && dist < 8.0
            )
            DispatchQueue.main.async {
                self.parent.pose = finalPose
            }
        }
    }
}
