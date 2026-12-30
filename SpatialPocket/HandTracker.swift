import Foundation
import Vision
import CoreVideo
import CoreGraphics

final class HandTracker: ObservableObject {
    @Published var cursorNormalized: CGPoint? = nil
    @Published var isPinching: Bool = false
    @Published var handDetected: Bool = false

    var onPinchTap: ((CGPoint) -> Void)?
    var onOpenPalm: (() -> Void)?

    private let visionQueue = DispatchQueue(label: "com.alaa.spatialpocket.handtracking", qos: .userInteractive)
    private let request: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 1
        return req
    }()

    private var frameCount = 0
    private var isProcessing = false
    private var wasPinching = false
    private var lastOpenPalmTime = Date.distantPast

    func reset() {
        DispatchQueue.main.async {
            self.cursorNormalized = nil
            self.isPinching = false
            self.handDetected = false
            self.wasPinching = false
        }
    }

    func process(pixelBuffer: CVPixelBuffer) {
        frameCount &+= 1
        guard frameCount % 3 == 0, !isProcessing else { return }
        isProcessing = true

        visionQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.isProcessing = false }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
            do {
                try handler.perform([self.request])
                guard let observation = self.request.results?.first else {
                    DispatchQueue.main.async {
                        self.handDetected = false
                        self.cursorNormalized = nil
                        self.isPinching = false
                        self.wasPinching = false
                    }
                    return
                }

                let indexTip = try observation.recognizedPoint(.indexTip)
                let thumbTip = try observation.recognizedPoint(.thumbTip)
                guard indexTip.confidence > 0.35, thumbTip.confidence > 0.35 else {
                    DispatchQueue.main.async {
                        self.handDetected = false
                        self.isPinching = false
                    }
                    return
                }

                let screenNorm = CGPoint(x: indexTip.location.x, y: 1.0 - indexTip.location.y)
                let dx = indexTip.location.x - thumbTip.location.x
                let dy = indexTip.location.y - thumbTip.location.y
                let pinchDist = hypot(dx, dy)
                let pinching = pinchDist < 0.055

                let openPalm = self.detectOpenPalm(observation)

                DispatchQueue.main.async {
                    self.handDetected = true
                    self.cursorNormalized = screenNorm
                    self.isPinching = pinching

                    if pinching && !self.wasPinching {
                        self.onPinchTap?(screenNorm)
                    }
                    self.wasPinching = pinching

                    if openPalm && Date().timeIntervalSince(self.lastOpenPalmTime) > 1.3 {
                        self.lastOpenPalmTime = Date()
                        self.onOpenPalm?()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.handDetected = false
                    self.isPinching = false
                }
            }
        }
    }

    private func detectOpenPalm(_ obs: VNHumanHandPoseObservation) -> Bool {
        let pairs: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName)] = [
            (.indexTip, .indexPIP),
            (.middleTip, .middlePIP),
            (.ringTip, .ringPIP),
            (.littleTip, .littlePIP)
        ]
        var extended = 0
        for (tip, pip) in pairs {
            if let t = try? obs.recognizedPoint(tip),
               let p = try? obs.recognizedPoint(pip),
               t.confidence > 0.35, p.confidence > 0.35,
               t.location.y > p.location.y + 0.04 {
                extended += 1
            }
        }
        return extended == 4
    }
}