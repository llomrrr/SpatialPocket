import Foundation
import Vision
import CoreGraphics
import ARKit
import ImageIO
import UIKit

final class HandTracker: ObservableObject {
    @Published var cursorPoint: CGPoint? = nil
    @Published var isPinching: Bool = false
    @Published var isHandVisible: Bool = false

    var onPinchDown: ((CGPoint) -> Void)?
    var onOpenPalm: (() -> Void)?

    private let visionQueue = DispatchQueue(label: "spatialpocket.handtracking", qos: .userInteractive)
    private var isProcessing = false
    private var frameCounter = 0
    private var wasPinching = false
    private var lastPalmTrigger = Date.distantPast
    private let handPoseRequest: VNDetectHumanHandPoseRequest = {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = 1
        return req
    }()

    func process(frame: ARFrame, viewSize: CGSize) {
        frameCounter += 1
        guard frameCounter % 3 == 0, !isProcessing, viewSize.width > 10 else { return }
        isProcessing = true

        let pixelBuffer = frame.capturedImage
        let orientation = Self.currentImageOrientation()

        visionQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.isProcessing = false }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
            do {
                try handler.perform([self.handPoseRequest])
                guard let observation = self.handPoseRequest.results?.first else {
                    DispatchQueue.main.async {
                        self.isHandVisible = false
                        self.isPinching = false
                        self.cursorPoint = nil
                        self.wasPinching = false
                    }
                    return
                }

                let indexTip = try observation.recognizedPoint(.indexTip)
                let thumbTip = try observation.recognizedPoint(.thumbTip)
                guard indexTip.confidence > 0.35, thumbTip.confidence > 0.35 else { return }

                let screenPoint = CGPoint(
                    x: indexTip.location.x * viewSize.width,
                    y: (1.0 - indexTip.location.y) * viewSize.height
                )

                let pinchDist = hypot(indexTip.location.x - thumbTip.location.x,
                                      indexTip.location.y - thumbTip.location.y)
                let pinchingNow = pinchDist < 0.052
                let isOpenPalm = self.detectOpenPalm(observation: observation)

                DispatchQueue.main.async {
                    self.isHandVisible = true
                    self.cursorPoint = screenPoint
                    self.isPinching = pinchingNow

                    if pinchingNow && !self.wasPinching {
                        self.onPinchDown?(screenPoint)
                    }
                    self.wasPinching = pinchingNow

                    if isOpenPalm && Date().timeIntervalSince(self.lastPalmTrigger) > 1.3 {
                        self.lastPalmTrigger = Date()
                        self.onOpenPalm?()
                    }
                }
            } catch {
                // Ignore transient Vision errors
            }
        }
    }

    private func detectOpenPalm(observation: VNHumanHandPoseObservation) -> Bool {
        let pairs: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName)] = [
            (.indexTip, .indexPIP),
            (.middleTip, .middlePIP),
            (.ringTip, .ringPIP),
            (.littleTip, .littlePIP)
        ]
        var extended = 0
        for (tipName, pipName) in pairs {
            if let tip = try? observation.recognizedPoint(tipName),
               let pip = try? observation.recognizedPoint(pipName),
               tip.confidence > 0.4, pip.confidence > 0.4,
               tip.location.y > pip.location.y + 0.03 {
                extended += 1
            }
        }
        return extended == 4
    }

    private static func currentImageOrientation() -> CGImagePropertyOrientation {
        switch UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first?.interfaceOrientation ?? .landscapeRight {
        case .portrait: return .right
        case .portraitUpsideDown: return .left
        case .landscapeLeft: return .down
        case .landscapeRight: return .up
        default: return .up
        }
    }
}
