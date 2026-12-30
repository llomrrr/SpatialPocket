import SwiftUI
import UIKit
import WebKit
import CoreMotion
import AVFoundation
import simd

/// Orientation-independent 3D head tracker using CoreMotion rotationMatrix.
/// Works identically in Portrait, Landscape Left, and Landscape Right with zero axis swap.
final class HeadRotationTracker {
    private let motionManager = CMMotionManager()
    private var baseRight: SIMD3<Float>?
    private var baseUp: SIMD3<Float>?
    private var baseForward: SIMD3<Float>?
    private(set) var isRunning = false

    func start() {
        guard motionManager.isDeviceMotionAvailable, !isRunning else { return }
        isRunning = true
        reset()
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        motionManager.stopDeviceMotionUpdates()
        reset()
    }

    func reset() {
        baseRight = nil
        baseUp = nil
        baseForward = nil
    }

    /// Returns (yawRightRadians, pitchUpRadians) relative to recentered head direction.
    func relativeAngles() -> (yaw: Float, pitch: Float) {
        guard let motion = motionManager.deviceMotion else { return (0, 0) }
        let m = motion.attitude.rotationMatrix
        // Back camera / eye look direction is local (0, 0, -1) transformed by M^T -> world frame
        let look = simd_normalize(SIMD3<Float>(Float(-m.m31), Float(-m.m32), Float(-m.m33)))

        if baseForward == nil {
            let worldUp = SIMD3<Float>(0, 0, 1)
            let right = simd_cross(look, worldUp)
            guard simd_length(right) > 0.05 else { return (0, 0) }
            let rNorm = simd_normalize(right)
            let uNorm = simd_normalize(simd_cross(rNorm, look))
            baseForward = look
            baseRight = rNorm
            baseUp = uNorm
            return (0, 0)
        }

        guard let bF = baseForward, let bR = baseRight, let bU = baseUp else { return (0, 0) }
        let dx = simd_dot(look, bR)
        let dy = simd_dot(look, bU)
        let dz = simd_dot(look, bF)

        let yaw = atan2(dx, max(dz, 0.05))
        let pitch = atan2(dy, max(dz, 0.05))
        return (yaw, pitch)
    }
}

final class VRBoxControllerView: UIView, WKNavigationDelegate {
    private let leftContainer = UIView()
    private let rightContainer = UIView()
    private let leftWeb: WKWebView
    private let rightWeb: WKWebView
    private let divider = UIView()
    private let leftReticle = UIView()
    private let rightReticle = UIView()

    // Dual AR camera preview layers sharing ONE lightweight AVCaptureSession
    private let captureSession = AVCaptureSession()
    private let cameraQueue = DispatchQueue(label: "com.alaa.spatialpocket.vrcam", qos: .userInitiated)
    private var leftCamLayer: AVCaptureVideoPreviewLayer?
    private var rightCamLayer: AVCaptureVideoPreviewLayer?
    private var cameraConfigured = false
    private var arPassthroughEnabled = true

    private let headTracker = HeadRotationTracker()
    private var displayLink: CADisplayLink?
    private var syncTimer: Timer?

    private var lastURL: String = ""
    private var currentIPD: CGFloat = 0
    private var currentZoom: CGFloat = 1.0
    private var lastRecenter: Int = 0
    private var smoothYaw: CGFloat = 0
    private var smoothPitch: CGFloat = 0

    override init(frame: CGRect) {
        func makeConfig(muted: Bool) -> WKWebViewConfiguration {
            let c = WKWebViewConfiguration()
            c.allowsInlineMediaPlayback = true
            c.mediaTypesRequiringUserActionForPlayback = []
            c.allowsPictureInPictureMediaPlayback = true
            c.defaultWebpagePreferences.preferredContentMode = .desktop
            c.preferences.isElementFullscreenEnabled = true
            let ucc = WKUserContentController()
            ucc.addUserScript(WKUserScript(source: SpatialFullscreenJS.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            if muted {
                let muteJS = """
                setInterval(function() {
                    document.querySelectorAll('video,audio').forEach(function(m) { m.muted = true; });
                }, 400);
                """
                ucc.addUserScript(WKUserScript(source: muteJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
            }
            c.userContentController = ucc
            return c
        }

        self.leftWeb = WKWebView(frame: .zero, configuration: makeConfig(muted: false))
        self.rightWeb = WKWebView(frame: .zero, configuration: makeConfig(muted: true))
        super.init(frame: frame)

        backgroundColor = .black
        clipsToBounds = true

        leftContainer.backgroundColor = .black
        leftContainer.clipsToBounds = true
        rightContainer.backgroundColor = .black
        rightContainer.clipsToBounds = true

        setupCameraLayers()

        leftWeb.layer.cornerRadius = 18
        leftWeb.clipsToBounds = true
        leftWeb.navigationDelegate = self
        leftWeb.scrollView.contentInsetAdjustmentBehavior = .never
        leftWeb.layer.borderWidth = 1.0
        leftWeb.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor

        rightWeb.layer.cornerRadius = 18
        rightWeb.clipsToBounds = true
        rightWeb.isUserInteractionEnabled = false
        rightWeb.scrollView.contentInsetAdjustmentBehavior = .never
        rightWeb.layer.borderWidth = 1.0
        rightWeb.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor

        leftContainer.addSubview(leftWeb)
        rightContainer.addSubview(rightWeb)
        addSubview(leftContainer)
        addSubview(rightContainer)

        divider.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        addSubview(divider)

        for r in [leftReticle, rightReticle] {
            r.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            r.layer.cornerRadius = 2.5
            r.isUserInteractionEnabled = false
            addSubview(r)
        }

        headTracker.start()
        startTimers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        syncTimer?.invalidate()
        headTracker.stop()
        cameraQueue.async { [captureSession] in
            if captureSession.isRunning { captureSession.stopRunning() }
        }
    }

    private func setupCameraLayers() {
        let lLayer = AVCaptureVideoPreviewLayer(session: captureSession)
        lLayer.videoGravity = .resizeAspectFill
        leftContainer.layer.addSublayer(lLayer)
        leftCamLayer = lLayer

        let rLayer = AVCaptureVideoPreviewLayer(session: captureSession)
        rLayer.videoGravity = .resizeAspectFill
        rightContainer.layer.addSublayer(rLayer)
        rightCamLayer = rLayer

        cameraQueue.async { [weak self] in
            guard let self = self else { return }
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .hd1280x720
            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               let input = try? AVCaptureDeviceInput(device: device),
               self.captureSession.canAddInput(input) {
                self.captureSession.addInput(input)
                self.cameraConfigured = true
            }
            self.captureSession.commitConfiguration()
            if self.arPassthroughEnabled && self.cameraConfigured {
                self.captureSession.startRunning()
            }
        }
    }

    private func updateCameraVideoOrientation() {
        let videoOrientation: AVCaptureVideoOrientation
        let iface = window?.windowScene?.interfaceOrientation ?? .portrait
        switch iface {
        case .landscapeLeft: videoOrientation = .landscapeLeft
        case .landscapeRight: videoOrientation = .landscapeRight
        case .portraitUpsideDown: videoOrientation = .portraitUpsideDown
        default: videoOrientation = .portrait
        }
        for layer in [leftCamLayer, rightCamLayer] {
            if let conn = layer?.connection, conn.isVideoOrientationSupported {
                conn.videoOrientation = videoOrientation
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let halfW = bounds.width * 0.5
        leftContainer.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
        rightContainer.frame = CGRect(x: halfW, y: 0, width: halfW, height: bounds.height)
        leftCamLayer?.frame = leftContainer.bounds
        rightCamLayer?.frame = rightContainer.bounds
        divider.frame = CGRect(x: halfW - 0.5, y: 0, width: 1, height: bounds.height)
        leftReticle.frame = CGRect(x: halfW * 0.5 - 2.5, y: bounds.midY - 2.5, width: 5, height: 5)
        rightReticle.frame = CGRect(x: halfW + halfW * 0.5 - 2.5, y: bounds.midY - 2.5, width: 5, height: 5)
        updateCameraVideoOrientation()
    }

    private func startTimers() {
        let link = CADisplayLink(target: self, selector: #selector(tickHeadTracking))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link

        syncTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.syncRightEyeWithLeft()
        }
    }

    func apply(urlString: String, ipd: Double, zoom: Double, passthroughAR: Bool, recenterTrigger: Int) {
        self.currentIPD = CGFloat(ipd)
        self.currentZoom = CGFloat(zoom)

        if self.arPassthroughEnabled != passthroughAR {
            self.arPassthroughEnabled = passthroughAR
            leftCamLayer?.isHidden = !passthroughAR
            rightCamLayer?.isHidden = !passthroughAR
            cameraQueue.async { [weak self] in
                guard let self = self, self.cameraConfigured else { return }
                if passthroughAR {
                    if !self.captureSession.isRunning { self.captureSession.startRunning() }
                } else {
                    if self.captureSession.isRunning { self.captureSession.stopRunning() }
                }
            }
        }

        if recenterTrigger != lastRecenter {
            lastRecenter = recenterTrigger
            headTracker.reset()
            smoothYaw = 0
            smoothPitch = 0
        }

        if urlString != lastURL, let url = URL(string: urlString) {
            lastURL = urlString
            leftWeb.load(URLRequest(url: url))
            rightWeb.load(URLRequest(url: url))
        }
    }

    @objc private func tickHeadTracking() {
        let (rawYaw, rawPitch) = headTracker.relativeAngles()
        let alpha: CGFloat = 0.35
        smoothYaw += (CGFloat(rawYaw) - smoothYaw) * alpha
        smoothPitch += (CGFloat(rawPitch) - smoothPitch) * alpha

        let halfW = bounds.width * 0.5
        let w = max(halfW * 0.88 * currentZoom, 120)
        let h = w * (9.0 / 16.0)
        let focal = max(halfW, bounds.height) * 0.85

        // World-locked feel: turn head RIGHT -> screen moves LEFT; look UP -> screen moves DOWN
        let offsetX = -smoothYaw * focal
        let offsetY = smoothPitch * focal

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftWeb.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        rightWeb.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        leftWeb.center = CGPoint(x: halfW * 0.5 + offsetX - currentIPD * 0.5, y: bounds.midY + offsetY)
        rightWeb.center = CGPoint(x: halfW * 0.5 + offsetX + currentIPD * 0.5, y: bounds.midY + offsetY)
        CATransaction.commit()
    }

    private func syncRightEyeWithLeft() {
        let js = """
        (function(){
            var v = document.querySelector('video');
            return {
                url: location.href,
                scrollY: window.scrollY || 0,
                hasVideo: !!v,
                time: v ? v.currentTime : 0,
                paused: v ? v.paused : true
            };
        })();
        """
        leftWeb.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self, let dict = result as? [String: Any] else { return }
            if let leftHref = dict["url"] as? String,
               let rightHref = self.rightWeb.url?.absoluteString,
               leftHref != rightHref,
               let u = URL(string: leftHref) {
                self.rightWeb.load(URLRequest(url: u))
                return
            }
            let scrollY = (dict["scrollY"] as? Double) ?? 0
            let hasVideo = (dict["hasVideo"] as? Bool) ?? false
            let time = (dict["time"] as? Double) ?? 0
            let paused = (dict["paused"] as? Bool) ?? true

            var syncJS = "window.scrollTo(0, \(scrollY));"
            if hasVideo {
                syncJS += """
                var rv = document.querySelector('video');
                if (rv) {
                    rv.muted = true;
                    if (Math.abs(rv.currentTime - \(time)) > 0.45) rv.currentTime = \(time);
                    if (\(paused ? "true" : "false")) { rv.pause(); } else { rv.play().catch(function(){}); }
                }
                """
            }
            self.rightWeb.evaluateJavaScript(syncJS, completionHandler: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === leftWeb, let url = webView.url {
            if rightWeb.url?.absoluteString != url.absoluteString {
                rightWeb.load(URLRequest(url: url))
            }
        }
    }
}

struct VRBoxView: UIViewRepresentable {
    @ObservedObject var appState: AppState

    func makeUIView(context: Context) -> VRBoxControllerView {
        let view = VRBoxControllerView(frame: UIScreen.main.bounds)
        view.apply(
            urlString: appState.activeWindow?.urlString ?? "https://www.youtube.com",
            ipd: appState.vrIPD,
            zoom: appState.vrZoom,
            passthroughAR: appState.vrPassthroughAR,
            recenterTrigger: appState.vrRecenterTrigger
        )
        return view
    }

    func updateUIView(_ uiView: VRBoxControllerView, context: Context) {
        uiView.apply(
            urlString: appState.activeWindow?.urlString ?? "https://www.youtube.com",
            ipd: appState.vrIPD,
            zoom: appState.vrZoom,
            passthroughAR: appState.vrPassthroughAR,
            recenterTrigger: appState.vrRecenterTrigger
        )
    }
}