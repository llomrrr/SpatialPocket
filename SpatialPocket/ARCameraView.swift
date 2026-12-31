import SwiftUI
import UIKit
import ARKit
import SceneKit
import WebKit
import CoreMotion
import CoreImage
import simd

enum URLPolicy {
    private static let allowedSchemes: Set<String> = ["http", "https", "about", "blob", "data"]
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }
}

enum SpatialFullscreenJS {
    static let script = """
    (function() {
        if (window.__spatialFullscreenPatched) return;
        window.__spatialFullscreenPatched = true;

        try {
            Object.defineProperty(document, 'fullscreenEnabled', { get: function() { return true; }, configurable: true });
            Object.defineProperty(document, 'webkitFullscreenEnabled', { get: function() { return true; }, configurable: true });
        } catch(e) {}

        var fsStyle = document.createElement('style');
        fsStyle.textContent = `
          html.__spatial_fs, body.__spatial_fs { overflow: hidden !important; background: #000 !important; }
          .__spatial_fs_target {
            position: fixed !important; inset: 0 !important;
            width: 100vw !important; height: 100vh !important;
            max-width: 100vw !important; max-height: 100vh !important;
            z-index: 2147483647 !important; background: #000 !important;
            margin: 0 !important; padding: 0 !important;
          }
          .__spatial_fs_target video {
            width: 100% !important; height: 100% !important; object-fit: contain !important;
          }
        `;
        document.documentElement.appendChild(fsStyle);

        var currentTarget = null;
        function enterFS(el) {
            if (!el) return;
            if (currentTarget) currentTarget.classList.remove('__spatial_fs_target');
            currentTarget = el;
            currentTarget.classList.add('__spatial_fs_target');
            document.documentElement.classList.add('__spatial_fs');
            document.body && document.body.classList.add('__spatial_fs');
            try {
                Object.defineProperty(document, 'fullscreenElement', { get: function() { return currentTarget; }, configurable: true });
                Object.defineProperty(document, 'webkitFullscreenElement', { get: function() { return currentTarget; }, configurable: true });
            } catch(e) {}
            document.dispatchEvent(new Event('fullscreenchange'));
            document.dispatchEvent(new Event('webkitfullscreenchange'));
            window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spatialFullscreen &&
                window.webkit.messageHandlers.spatialFullscreen.postMessage(true);
        }

        function exitFS() {
            if (currentTarget) currentTarget.classList.remove('__spatial_fs_target');
            currentTarget = null;
            document.documentElement.classList.remove('__spatial_fs');
            document.body && document.body.classList.remove('__spatial_fs');
            try {
                Object.defineProperty(document, 'fullscreenElement', { get: function() { return null; }, configurable: true });
                Object.defineProperty(document, 'webkitFullscreenElement', { get: function() { return null; }, configurable: true });
            } catch(e) {}
            document.dispatchEvent(new Event('fullscreenchange'));
            document.dispatchEvent(new Event('webkitfullscreenchange'));
            window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spatialFullscreen &&
                window.webkit.messageHandlers.spatialFullscreen.postMessage(false);
        }

        Element.prototype.requestFullscreen = function() {
            enterFS(this);
            return Promise.resolve();
        };
        Element.prototype.webkitRequestFullscreen = function() {
            enterFS(this);
            return Promise.resolve();
        };
        Document.prototype.exitFullscreen = function() {
            exitFS();
            return Promise.resolve();
        };
        Document.prototype.webkitExitFullscreen = function() {
            exitFS();
            return Promise.resolve();
        };
    })();
    """
}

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

    func relativeAngles() -> (yaw: Float, pitch: Float) {
        guard let motion = motionManager.deviceMotion else { return (0, 0) }
        let m = motion.attitude.rotationMatrix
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
        return (atan2(dx, max(dz, 0.05)), atan2(dy, max(dz, 0.05)))
    }
}

final class CornerArcResizeHandle: UIView {
    private let arcLayer = CAShapeLayer()
    private var isHighlighted = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        arcLayer.fillColor = UIColor.clear.cgColor
        arcLayer.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
        arcLayer.lineWidth = 4.5
        arcLayer.lineCap = .round
        layer.addSublayer(arcLayer)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        let center = CGPoint(x: bounds.width - 24, y: bounds.height - 24)
        path.addArc(withCenter: center, radius: 22, startAngle: 0.08, endAngle: (.pi / 2) - 0.08, clockwise: true)
        arcLayer.path = path.cgPath
        arcLayer.frame = bounds
    }

    func setHighlighted(_ active: Bool) {
        guard isHighlighted != active else { return }
        isHighlighted = active
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        arcLayer.strokeColor = active
            ? UIColor.systemCyan.withAlphaComponent(1.0).cgColor
            : UIColor.white.withAlphaComponent(0.55).cgColor
        arcLayer.lineWidth = active ? 6.5 : 4.5
        CATransaction.commit()
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed: setHighlighted(true)
        default: setHighlighted(false)
        }
    }
}

final class FloatingDragPill: UIView {
    private let pillLayer = UIView()
    private var isHighlighted = false
    private var isSnapped = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        pillLayer.backgroundColor = UIColor.white.withAlphaComponent(0.76)
        pillLayer.layer.cornerRadius = 3.0
        pillLayer.layer.shadowColor = UIColor.black.cgColor
        pillLayer.layer.shadowOpacity = 0.55
        pillLayer.layer.shadowRadius = 6
        pillLayer.layer.shadowOffset = CGSize(width: 0, height: 2)
        pillLayer.isUserInteractionEnabled = false
        addSubview(pillLayer)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pw: CGFloat = 112
        let ph: CGFloat = 6
        pillLayer.frame = CGRect(x: (bounds.width - pw) * 0.5, y: (bounds.height - ph) * 0.5, width: pw, height: ph)
    }

    func setVisualState(highlighted: Bool, snappedToWall: Bool) {
        guard isHighlighted != highlighted || isSnapped != snappedToWall else { return }
        isHighlighted = highlighted
        isSnapped = snappedToWall
        UIView.animate(withDuration: 0.14) {
            if snappedToWall {
                self.pillLayer.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.98)
            } else if highlighted {
                self.pillLayer.backgroundColor = UIColor.white
            } else {
                self.pillLayer.backgroundColor = UIColor.white.withAlphaComponent(0.76)
            }
            self.pillLayer.transform = (highlighted || snappedToWall)
                ? CGAffineTransform(scaleX: 1.08, y: 1.2)
                : .identity
        }
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed: setVisualState(highlighted: true, snappedToWall: isSnapped)
        default: setVisualState(highlighted: false, snappedToWall: isSnapped)
        }
    }
}

final class SpatialWindowNode: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let id: UUID
    let rootView: UIView
    let container: UIView
    let dragPill: FloatingDragPill
    let closeButton: UIButton
    let pinButton: UIButton
    let resizeHandle: CornerArcResizeHandle
    let webView: WKWebView

    var anchor: ARAnchor?
    var anchorTransform: simd_float4x4 = matrix_identity_float4x4
    var scale: CGFloat = 1.0
    var savedScaleBeforeFS: CGFloat = 1.0
    var isVideoFullscreen: Bool = false
    var isPinned: Bool = true {
        didSet { updatePinButtonStyle() }
    }
    var isWallMounted: Bool = false {
        didSet { updateShadowStyle() }
    }
    var gyroYawOffset: Float = 0.0
    var gyroPitchOffset: Float = 0.0
    var lastCorners: [CGPoint] = []
    var lastNavigationToken: Int = -1
    var isSelected: Bool = false {
        didSet { updateBorderStyle() }
    }

    var onNavigationState: ((UUID, Bool, Bool, Bool, String?) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onTogglePin: ((UUID) -> Void)?

    static let baseWidth: CGFloat = 720
    static let screenHeight: CGFloat = 404
    static let barSpaceBelow: CGFloat = 32
    static let baseHeight: CGFloat = screenHeight + barSpaceBelow

    init(item: SpatialWindowItem, slotIndex: Int) {
        self.id = item.id
        self.isPinned = item.isPinned
        self.rootView = UIView(frame: CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.baseHeight))
        self.container = UIView(frame: CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.screenHeight))
        self.dragPill = FloatingDragPill(frame: CGRect(x: (Self.baseWidth - 150) * 0.5, y: Self.screenHeight + 3, width: 150, height: 26))
        self.closeButton = UIButton(type: .system)
        self.pinButton = UIButton(type: .system)
        self.resizeHandle = CornerArcResizeHandle(frame: CGRect(x: Self.baseWidth - 56, y: Self.screenHeight - 56, width: 56, height: 56))

        let slotOffsets: [(Float, Float)] = [
            (0.0, 0.0), (0.95, 0.0), (-0.95, 0.0), (0.0, 0.48)
        ]
        let (yaw, pitch) = slotOffsets[min(slotIndex, slotOffsets.count - 1)]
        self.gyroYawOffset = yaw
        self.gyroPitchOffset = pitch

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.isElementFullscreenEnabled = true

        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: SpatialFullscreenJS.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        self.webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.screenHeight),
            configuration: config
        )

        super.init()
        ucc.add(self, name: "spatialFullscreen")

        rootView.backgroundColor = .clear
        rootView.clipsToBounds = false
        rootView.layer.anchorPoint = .zero
        rootView.layer.position = .zero
        rootView.bounds = CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.baseHeight)
        rootView.layer.contentsScale = UIScreen.main.scale
        rootView.layer.allowsEdgeAntialiasing = true
        rootView.layer.shadowPath = UIBezierPath(roundedRect: container.bounds, cornerRadius: 24).cgPath
        rootView.isHidden = true

        container.backgroundColor = UIColor(white: 0.06, alpha: 0.96)
        container.clipsToBounds = true
        container.layer.cornerRadius = 24
        container.layer.minificationFilter = .trilinear
        container.layer.magnificationFilter = .trilinear
        container.layer.contentsScale = UIScreen.main.scale
        container.layer.allowsEdgeAntialiasing = true

        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        webView.uiDelegate = self
        container.addSubview(webView)
        container.addSubview(resizeHandle)

        let closeCfg = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: closeCfg), for: .normal)
        closeButton.tintColor = UIColor.white.withAlphaComponent(0.9)
        closeButton.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        closeButton.layer.cornerRadius = 12
        closeButton.layer.borderWidth = 0.8
        closeButton.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor
        closeButton.frame = CGRect(x: (Self.baseWidth * 0.5) - 110, y: Self.screenHeight + 4, width: 24, height: 24)
        closeButton.isPointerInteractionEnabled = true
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        pinButton.layer.cornerRadius = 12
        pinButton.layer.borderWidth = 0.8
        pinButton.frame = CGRect(x: (Self.baseWidth * 0.5) + 86, y: Self.screenHeight + 4, width: 24, height: 24)
        pinButton.isPointerInteractionEnabled = true
        pinButton.addTarget(self, action: #selector(pinTapped), for: .touchUpInside)

        rootView.addSubview(container)
        rootView.addSubview(dragPill)
        rootView.addSubview(closeButton)
        pinButton.isHidden = true; rootView.addSubview(pinButton)

        updateBorderStyle()
        updateShadowStyle()
        updatePinButtonStyle()
    }

    func cleanup() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "spatialFullscreen")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "spatialFullscreen", let enter = message.body as? Bool else { return }
        DispatchQueue.main.async {
            if enter && !self.isVideoFullscreen {
                self.savedScaleBeforeFS = self.scale
                self.scale = min(max(self.scale * 1.38, 1.25), 2.15)
                self.isVideoFullscreen = true
                self.lastCorners.removeAll()
            } else if !enter && self.isVideoFullscreen {
                self.scale = self.savedScaleBeforeFS
                self.isVideoFullscreen = false
                self.lastCorners.removeAll()
            }
        }
    }

    private func updateBorderStyle() {
        container.layer.borderWidth = isSelected ? 1.6 : 0.9
        container.layer.borderColor = isSelected
            ? UIColor.systemCyan.withAlphaComponent(0.70).cgColor
            : UIColor.white.withAlphaComponent(0.28).cgColor
    }

    private func updatePinButtonStyle() {
        let sym = isPinned ? "pin.fill" : "pin.slash"
        let cfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        pinButton.setImage(UIImage(systemName: sym, withConfiguration: cfg), for: .normal)
        if isPinned {
            pinButton.tintColor = .black
            pinButton.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.95)
            pinButton.layer.borderColor = UIColor.systemCyan.cgColor
        } else {
            pinButton.tintColor = UIColor.white.withAlphaComponent(0.9)
            pinButton.backgroundColor = UIColor.white.withAlphaComponent(0.22)
            pinButton.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor
        }
    }

    private func updateShadowStyle() {
        rootView.layer.shadowColor = UIColor.black.cgColor
        if isWallMounted {
            rootView.layer.shadowOpacity = 0.62
            rootView.layer.shadowRadius = 15
            rootView.layer.shadowOffset = CGSize(width: 0, height: 8)
        } else {
            rootView.layer.shadowOpacity = 0.48
            rootView.layer.shadowRadius = 24
            rootView.layer.shadowOffset = CGSize(width: 0, height: 14)
        }
    }

    @objc private func closeTapped() { onClose?(id) }
    @objc private func pinTapped() { onTogglePin?(id) }

    func loadIfNeeded(item: SpatialWindowItem) {
        if item.navigationToken != lastNavigationToken {
            lastNavigationToken = item.navigationToken
            if let url = URL(string: item.urlString), URLPolicy.isAllowed(url) {
                webView.load(URLRequest(url: url))
            }
        }
    }

    // Unified URL validation for BOTH normal navigation and target="_blank" links
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, URLPolicy.isAllowed(url) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onNavigationState?(id, true, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onNavigationState?(id, false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        onNavigationState?(id, false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        onNavigationState?(id, false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           let url = navigationAction.request.url,
           URLPolicy.isAllowed(url) {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

final class SpatialAREngineView: UIView, ARSessionDelegate, UIGestureRecognizerDelegate {
    private let leftStage = UIView(frame: .zero)
    private let rightMirrorView = UIView(frame: .zero)
    private let rightMirrorLayer = CALayer()
    private let vrDivider = UIView(frame: .zero)
    private let leftVignette = CAShapeLayer()
    private let rightVignette = CAShapeLayer()

    private let arView = ARSCNView(frame: .zero)
    private let dimOverlay = UIView(frame: .zero)
    private let cinemaGradient = CAGradientLayer()
    private let occlusionHandView = UIImageView(frame: .zero)

    private var nodes: [UUID: SpatialWindowNode] = [:]
    private var orderedIDs: [UUID] = []
    private var activeID: UUID?
    private var lastBroughtToFrontID: UUID?

    private var displayLink: CADisplayLink?
    private var currentMode: EnvironmentMode = .ar
    private var occlusionEnabled: Bool = true
    private var isVRMode: Bool = false
    private var vrIPD: CGFloat = 0
    private var vrZoom: CGFloat = 1.0
    private var vrLensCurve: CGFloat = 0.35
    private var arRunning = false

    private let headTracker = HeadRotationTracker()
    private let occlusionQueue = DispatchQueue(label: "com.alaa.spatialpocket.occlusion", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var isProcessingOcclusion = false
    private var occlusionFrameCounter = 0
    private var vrMirrorFrameCounter = 0

    private var lastRecenterTrigger: Int = 0
    private var lastBackTrigger: Int = 0
    private var lastForwardTrigger: Int = 0
    private var lastReloadTrigger: Int = 0

    private let baseScreenWidthMeters: Float = 0.94
    private let wakeDeadbandPoints: CGFloat = 0.90
    private let smoothThresholdPoints: CGFloat = 2.6

    private var resizeStartScale: CGFloat = 1.0
    private var dragStartTransform: simd_float4x4 = matrix_identity_float4x4
    private var dragStartGyroYaw: Float = 0
    private var dragStartGyroPitch: Float = 0
    private var isDraggingWindow = false

    var onNavigationState: ((UUID, Bool, Bool, Bool, String?) -> Void)?
    var onCloseWindow: ((UUID) -> Void)?
    var onSelectWindow: ((UUID) -> Void)?
    var onTogglePin: ((UUID) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true

        leftStage.backgroundColor = .black
        leftStage.clipsToBounds = true
        addSubview(leftStage)

        rightMirrorView.backgroundColor = .black
        rightMirrorView.clipsToBounds = true
        rightMirrorView.isUserInteractionEnabled = false
        rightMirrorView.isHidden = true
        rightMirrorLayer.contentsGravity = .resizeAspectFill
        rightMirrorView.layer.addSublayer(rightMirrorLayer)
        addSubview(rightMirrorView)

        vrDivider.backgroundColor = UIColor.white.withAlphaComponent(0.24)
        vrDivider.isHidden = true
        vrDivider.isUserInteractionEnabled = false
        addSubview(vrDivider)

        for v in [leftVignette, rightVignette] {
            v.fillRule = .evenOdd
            v.fillColor = UIColor.black.cgColor
            v.isHidden = true
        }
        leftStage.layer.addSublayer(leftVignette)
        rightMirrorView.layer.addSublayer(rightVignette)

        arView.backgroundColor = .black
        arView.clipsToBounds = true
        arView.autoenablesDefaultLighting = false
        arView.automaticallyUpdatesLighting = false
        arView.session.delegate = self
        leftStage.addSubview(arView)

        dimOverlay.backgroundColor = .clear
        dimOverlay.isUserInteractionEnabled = false
        cinemaGradient.type = .radial
        cinemaGradient.colors = [
            UIColor(red: 0.08, green: 0.09, blue: 0.22, alpha: 0.96).cgColor,
            UIColor(red: 0.02, green: 0.02, blue: 0.06, alpha: 1.0).cgColor
        ]
        cinemaGradient.startPoint = CGPoint(x: 0.5, y: 0.45)
        cinemaGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        cinemaGradient.isHidden = true
        dimOverlay.layer.addSublayer(cinemaGradient)
        leftStage.addSubview(dimOverlay)

        // Foreground hand/person cutout layer so hands naturally pass IN FRONT of floating screens
        occlusionHandView.backgroundColor = .clear
        occlusionHandView.contentMode = .scaleAspectFill
        occlusionHandView.isUserInteractionEnabled = false
        occlusionHandView.clipsToBounds = true
        leftStage.addSubview(occlusionHandView)

        startDisplayLink()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopDisplayLink()
        stopAR()
        headTracker.stop()
        for node in nodes.values { node.cleanup() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutStages()

        if bounds.width > 10 && bounds.height > 10 {
            updateTrackingEngineForCurrentMode()
        }
    }

    private func layoutStages() {
        if isVRMode {
            let halfW = bounds.width * 0.5
            leftStage.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
            rightMirrorView.frame = CGRect(x: halfW, y: 0, width: halfW, height: bounds.height)
            rightMirrorView.isHidden = false
            vrDivider.frame = CGRect(x: halfW - 0.5, y: 0, width: 1, height: bounds.height)
            vrDivider.isHidden = false
            updateVignettes()
        } else {
            leftStage.frame = bounds
            rightMirrorView.isHidden = true
            vrDivider.isHidden = true
            leftVignette.isHidden = true
            rightVignette.isHidden = true
        }

        arView.frame = leftStage.bounds
        dimOverlay.frame = leftStage.bounds
        cinemaGradient.frame = dimOverlay.bounds
        occlusionHandView.frame = leftStage.bounds
        rightMirrorLayer.frame = rightMirrorView.bounds
        leftStage.bringSubviewToFront(occlusionHandView)
        if isVRMode {
            leftVignette.zPosition = 999
            rightVignette.zPosition = 999
        }
    }

    private func updateVignettes() {
        let curve = max(0, min(1, vrLensCurve))
        let show = isVRMode && curve > 0.02
        leftVignette.isHidden = !show
        rightVignette.isHidden = !show
        guard show else { return }

        let inset = curve * 18.0
        let radius = 16.0 + curve * 88.0
        for (layer, target) in [(leftVignette, leftStage.bounds), (rightVignette, rightMirrorView.bounds)] {
            let path = UIBezierPath(rect: target)
            let holeRect = target.insetBy(dx: inset, dy: inset)
            let hole = UIBezierPath(roundedRect: holeRect, cornerRadius: radius)
            path.append(hole)
            layer.path = path.cgPath
            layer.frame = target
        }
    }

    private func updateTrackingEngineForCurrentMode() {
        if currentMode == .ar {
            headTracker.stop()
            if !arRunning { startAR() }
        } else {
            if arRunning { stopAR() }
            if !headTracker.isRunning { headTracker.start() }
        }
    }

    private func startAR() {
        guard ARWorldTrackingConfiguration.isSupported else { return }
        arRunning = true
        arView.isHidden = false
        occlusionHandView.isHidden = !occlusionEnabled

        // Clear stale anchor references before resetTracking/removeExistingAnchors
        for node in nodes.values {
            node.anchor = nil
            node.lastCorners.removeAll()
        }

        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.isLightEstimationEnabled = false
        config.isAutoFocusEnabled = true

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }

        if occlusionEnabled && ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        } else if occlusionEnabled && ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation) {
            config.frameSemantics.insert(.personSegmentation)
        }

        if let bestFormat = ARWorldTrackingConfiguration.supportedVideoFormats.max(by: {
            if $0.framesPerSecond != $1.framesPerSecond {
                return $0.framesPerSecond < $1.framesPerSecond
            }
            return ($0.imageResolution.width * $0.imageResolution.height) < ($1.imageResolution.width * $1.imageResolution.height)
        }) {
            config.videoFormat = bestFormat
        }

        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    private func stopAR() {
        arRunning = false
        arView.session.pause()
        arView.isHidden = true
        occlusionHandView.isHidden = true
        occlusionHandView.image = nil
        // Clear stale anchors cleanly so returning to AR always re-places windows
        for node in nodes.values {
            node.anchor = nil
            node.lastCorners.removeAll()
        }
    }

    private func startDisplayLink() {
        stopDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(syncAllWindows))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func apply(state: AppState) {
        let modeChanged = (currentMode != state.environmentMode)
        let occlusionChanged = (occlusionEnabled != state.occlusionEnabled)
        let vrChanged = (isVRMode != state.isVRMode)

        self.currentMode = state.environmentMode
        self.occlusionEnabled = state.occlusionEnabled
        self.isVRMode = state.isVRMode
        self.vrIPD = CGFloat(state.vrIPD)
        self.vrZoom = CGFloat(state.vrZoom)
        self.vrLensCurve = CGFloat(state.vrLensCurve)
        self.activeID = state.activeWindowID

        if vrChanged {
            layoutStages()
            for node in nodes.values { node.lastCorners.removeAll() }
        } else if isVRMode {
            updateVignettes()
        }

        switch state.environmentMode {
        case .ar:
            cinemaGradient.isHidden = true
            dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(CGFloat(state.immersionDim))
        case .black:
            cinemaGradient.isHidden = true
            dimOverlay.backgroundColor = .black
        case .cinema:
            dimOverlay.backgroundColor = .clear
            cinemaGradient.isHidden = false
            cinemaGradient.frame = dimOverlay.bounds
        }

        if modeChanged {
            updateTrackingEngineForCurrentMode()
        } else if occlusionChanged && currentMode == .ar {
            occlusionHandView.isHidden = !occlusionEnabled
            if !occlusionEnabled { occlusionHandView.image = nil }
            startAR()
        }

        let incomingIDs = Set(state.windows.map(\.id))
        for (id, node) in nodes where !incomingIDs.contains(id) {
            if let anchor = node.anchor {
                arView.session.remove(anchor: anchor)
            }
            node.cleanup()
            node.rootView.removeFromSuperview()
            nodes.removeValue(forKey: id)
        }

        orderedIDs = state.windows.map(\.id)

        for (index, item) in state.windows.enumerated() {
            let node: SpatialWindowNode
            if let existing = nodes[item.id] {
                node = existing
            } else {
                node = SpatialWindowNode(item: item, slotIndex: index)
                node.onNavigationState = { [weak self] id, loading, back, fwd, url in
                    self?.onNavigationState?(id, loading, back, fwd, url)
                }
                node.onClose = { [weak self] id in
                    self?.onCloseWindow?(id)
                }
                node.onTogglePin = { [weak self] id in
                    self?.onTogglePin?(id)
                }

                let panDrag = UIPanGestureRecognizer(target: self, action: #selector(handleWindowDrag(_:)))
                panDrag.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                node.dragPill.addGestureRecognizer(panDrag)

                let panResize = UIPanGestureRecognizer(target: self, action: #selector(handleCornerResize(_:)))
                panResize.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                node.resizeHandle.addGestureRecognizer(panResize)

                let tapSelect = UITapGestureRecognizer(target: self, action: #selector(handleWindowTap(_:)))
                tapSelect.cancelsTouchesInView = false
                tapSelect.delegate = self
                node.rootView.addGestureRecognizer(tapSelect)

                leftStage.insertSubview(node.rootView, belowSubview: occlusionHandView)
                nodes[item.id] = node
                placeAnchorIfReady(for: node, slotIndex: index)
            }

            if node.isPinned != item.isPinned {
                node.isPinned = item.isPinned
                if item.isPinned && currentMode == .ar {
                    placeAnchorAtCurrentTransform(for: node)
                }
            }

            let selected = (item.id == state.activeWindowID)
            if node.isSelected != selected {
                node.isSelected = selected
            }
            node.loadIfNeeded(item: item)
        }

        if let activeID = activeID, activeID != lastBroughtToFrontID, let activeNode = nodes[activeID] {
            lastBroughtToFrontID = activeID
            leftStage.insertSubview(activeNode.rootView, belowSubview: occlusionHandView)
        }

        if state.recenterTrigger != lastRecenterTrigger {
            lastRecenterTrigger = state.recenterTrigger
            recenterAllWindows()
        }

        if let activeID = activeID, let activeNode = nodes[activeID] {
            if state.backTrigger != lastBackTrigger {
                lastBackTrigger = state.backTrigger
                if activeNode.webView.canGoBack { activeNode.webView.goBack() }
            }
            if state.forwardTrigger != lastForwardTrigger {
                lastForwardTrigger = state.forwardTrigger
                if activeNode.webView.canGoForward { activeNode.webView.goForward() }
            }
            if state.reloadTrigger != lastReloadTrigger {
                lastReloadTrigger = state.reloadTrigger
                activeNode.webView.reload()
            }
        }
    }

    private func focusWindow(id: UUID) {
        activeID = id
        for (nid, node) in nodes {
            let sel = (nid == id)
            if node.isSelected != sel { node.isSelected = sel }
        }
        if lastBroughtToFrontID != id, let node = nodes[id] {
            lastBroughtToFrontID = id
            leftStage.insertSubview(node.rootView, belowSubview: occlusionHandView)
        }
        onSelectWindow?(id)
    }

    private func nodeFor(subview: UIView?) -> SpatialWindowNode? {
        guard let v = subview else { return nil }
        return nodes.values.first { $0.rootView === v || $0.container === v || $0.dragPill === v || $0.resizeHandle === v }
    }

    @objc private func handleWindowTap(_ gesture: UITapGestureRecognizer) {
        if let node = nodeFor(subview: gesture.view) {
            focusWindow(id: node.id)
        }
    }

    @objc private func handleCornerResize(_ gesture: UIPanGestureRecognizer) {
        guard let node = nodeFor(subview: gesture.view) else { return }
        switch gesture.state {
        case .began:
            focusWindow(id: node.id)
            resizeStartScale = node.scale
            node.resizeHandle.setHighlighted(true)
        case .changed:
            let translation = gesture.translation(in: leftStage)
            let delta = (translation.x + translation.y) / 260.0
            node.scale = min(max(resizeStartScale + delta, 0.52), 2.25)
        default:
            node.resizeHandle.setHighlighted(false)
        }
    }

    private func wallMountedTransform(at screenPoint: CGPoint, cameraTransform: simd_float4x4) -> simd_float4x4? {
        let query = arView.raycastQuery(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .vertical)
            ?? arView.raycastQuery(from: screenPoint, allowing: .estimatedPlane, alignment: .vertical)
        guard let q = query,
              let hit = arView.session.raycast(q).first else { return nil }

        let hitPos = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
        let camPos = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)

        var normal = SIMD3<Float>(hit.worldTransform.columns.1.x, hit.worldTransform.columns.1.y, hit.worldTransform.columns.1.z)
        normal.y = 0
        if simd_length(normal) < 0.01 { return nil }
        normal = simd_normalize(normal)

        let toCam = camPos - hitPos
        if simd_dot(normal, toCam) < 0 { normal = -normal }

        let dist = simd_length(toCam)
        guard dist > 0.55 && dist < 8.0 else { return nil }

        let up = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(up, normal))
        let trueUp = simd_normalize(simd_cross(normal, right))
        let mountedPos = hitPos + normal * 0.025

        var result = matrix_identity_float4x4
        result.columns.0 = SIMD4<Float>(right.x, right.y, right.z, 0)
        result.columns.1 = SIMD4<Float>(trueUp.x, trueUp.y, trueUp.z, 0)
        result.columns.2 = SIMD4<Float>(normal.x, normal.y, normal.z, 0)
        result.columns.3 = SIMD4<Float>(mountedPos.x, mountedPos.y, mountedPos.z, 1)
        return result
    }

    @objc private func handleWindowDrag(_ gesture: UIPanGestureRecognizer) {
        guard let node = nodeFor(subview: gesture.view) else { return }
        if currentMode == .ar {
            guard let frame = arView.session.currentFrame else { return }
            let dragPoint = gesture.location(in: leftStage)

            switch gesture.state {
            case .began:
                isDraggingWindow = true
                focusWindow(id: node.id)
                dragStartTransform = node.anchorTransform
                node.dragPill.setVisualState(highlighted: true, snappedToWall: node.isWallMounted)
            case .changed:
                let wallCheckPoint = CGPoint(x: dragPoint.x, y: max(dragPoint.y - 120, 20))
                if let wallTransform = wallMountedTransform(at: wallCheckPoint, cameraTransform: frame.camera.transform) {
                    node.anchorTransform = wallTransform
                    node.isWallMounted = true
                    node.dragPill.setVisualState(highlighted: true, snappedToWall: true)
                } else {
                    let t = gesture.translation(in: leftStage)
                    let camRight = SIMD3<Float>(frame.camera.transform.columns.0.x, frame.camera.transform.columns.0.y, frame.camera.transform.columns.0.z)
                    let camUp = SIMD3<Float>(frame.camera.transform.columns.1.x, frame.camera.transform.columns.1.y, frame.camera.transform.columns.1.z)
                    let scaleFactor: Float = 0.0022
                    let offset = camRight * Float(t.x) * scaleFactor - camUp * Float(t.y) * scaleFactor

                    var nextTransform = dragStartTransform
                    nextTransform.columns.3.x += offset.x
                    nextTransform.columns.3.y += offset.y
                    nextTransform.columns.3.z += offset.z
                    node.anchorTransform = nextTransform
                    node.isWallMounted = false
                    node.dragPill.setVisualState(highlighted: true, snappedToWall: false)
                }
            case .ended, .cancelled:
                isDraggingWindow = false
                node.dragPill.setVisualState(highlighted: false, snappedToWall: node.isWallMounted)
                placeAnchorAtCurrentTransform(for: node)
            default:
                break
            }
        } else {
            switch gesture.state {
            case .began:
                focusWindow(id: node.id)
                dragStartGyroYaw = node.gyroYawOffset
                dragStartGyroPitch = node.gyroPitchOffset
                node.dragPill.setVisualState(highlighted: true, snappedToWall: false)
            case .changed:
                let t = gesture.translation(in: leftStage)
                node.gyroYawOffset = dragStartGyroYaw + Float(t.x) * 0.003
                node.gyroPitchOffset = dragStartGyroPitch - Float(t.y) * 0.003
            default:
                node.dragPill.setVisualState(highlighted: false, snappedToWall: false)
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    private func anchorTransform(slotIndex: Int, relativeTo cam: simd_float4x4) -> simd_float4x4 {
        let offsets: [(Float, Float, Float, Float)] = [
            (0.0,   0.0,  -1.25,  0.0),
            (0.98,  0.0,  -1.15, -0.34),
            (-0.98, 0.0,  -1.15,  0.34),
            (0.0,   0.58, -1.20,  0.0)
        ]
        let (ox, oy, oz, yaw) = offsets[min(slotIndex, offsets.count - 1)]

        var translation = matrix_identity_float4x4
        translation.columns.3 = SIMD4<Float>(ox, oy, oz, 1.0)

        let cosY = cos(yaw)
        let sinY = sin(yaw)
        var rotation = matrix_identity_float4x4
        rotation.columns.0 = SIMD4<Float>(cosY, 0, -sinY, 0)
        rotation.columns.2 = SIMD4<Float>(sinY, 0, cosY, 0)

        return simd_mul(cam, simd_mul(translation, rotation))
    }

    private func placeAnchorAtCurrentTransform(for node: SpatialWindowNode) {
        guard currentMode == .ar else { return }
        if let old = node.anchor { arView.session.remove(anchor: old) }
        let committed = ARAnchor(name: "SpatialWindow-\(node.id.uuidString)", transform: node.anchorTransform)
        arView.session.add(anchor: committed)
        node.anchor = committed
        node.lastCorners.removeAll()
    }

    private func placeAnchorIfReady(for node: SpatialWindowNode, slotIndex: Int) {
        guard currentMode == .ar, let frame = arView.session.currentFrame else { return }
        if let old = node.anchor { arView.session.remove(anchor: old) }
        let target = anchorTransform(slotIndex: slotIndex, relativeTo: frame.camera.transform)
        let anchor = ARAnchor(name: "SpatialWindow-\(node.id.uuidString)", transform: target)
        arView.session.add(anchor: anchor)
        node.anchor = anchor
        node.anchorTransform = target
        node.isWallMounted = false
        node.lastCorners.removeAll()
    }

    private func recenterAllWindows() {
        if currentMode == .ar {
            for (idx, id) in orderedIDs.enumerated() {
                if let node = nodes[id] {
                    placeAnchorIfReady(for: node, slotIndex: idx)
                }
            }
        } else {
            headTracker.reset()
            let slotOffsets: [(Float, Float)] = [(0.0, 0.0), (0.95, 0.0), (-0.95, 0.0), (0.0, 0.48)]
            for (idx, id) in orderedIDs.enumerated() {
                if let node = nodes[id] {
                    let (y, p) = slotOffsets[min(idx, slotOffsets.count - 1)]
                    node.gyroYawOffset = y
                    node.gyroPitchOffset = p
                }
            }
        }
    }

    // Performance fix: only update anchor transforms when ARKit actually reports updated anchors
    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        guard currentMode == .ar, !isDraggingWindow else { return }
        let updates = anchors.map { ($0.identifier, $0.transform) }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            for (id, transform) in updates {
                if let node = self.nodes.values.first(where: { $0.anchor?.identifier == id }), node.isPinned {
                    node.anchorTransform = transform
                }
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard currentMode == .ar else { return }

        // Only dispatch to main if a window genuinely lacks an anchor
        let needsPlacement = nodes.values.contains { $0.anchor == nil }
        if needsPlacement {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                for (idx, id) in self.orderedIDs.enumerated() {
                    if let node = self.nodes[id], node.anchor == nil {
                        self.placeAnchorIfReady(for: node, slotIndex: idx)
                    }
                }
            }
        }

        // Hand / person occlusion cutout compositing at ~20Hz on background GPU queue
        if occlusionEnabled, let segBuffer = frame.segmentationBuffer {
            occlusionFrameCounter &+= 1
            guard occlusionFrameCounter % 3 == 0, !isProcessingOcclusion else { return }
            isProcessingOcclusion = true
            let camBuffer = frame.capturedImage
            let iface = window?.windowScene?.interfaceOrientation ?? .portrait
            occlusionQueue.async { [weak self] in
                self?.processHandOcclusion(cameraBuffer: camBuffer, segBuffer: segBuffer, orientation: iface)
            }
        }
    }

    private func processHandOcclusion(cameraBuffer: CVPixelBuffer, segBuffer: CVPixelBuffer, orientation: UIInterfaceOrientation) {
        defer { isProcessingOcclusion = false }

        var camImg = CIImage(cvPixelBuffer: cameraBuffer)
        var maskImg = CIImage(cvPixelBuffer: segBuffer)

        // Match interface orientation
        let cgOrient: CGImagePropertyOrientation
        switch orientation {
        case .landscapeLeft: cgOrient = .down
        case .landscapeRight: cgOrient = .up
        case .portraitUpsideDown: cgOrient = .left
        default: cgOrient = .right
        }
        camImg = camImg.oriented(cgOrient)
        maskImg = maskImg.oriented(cgOrient)

        // Scale mask to match camera image extent
        let sx = camImg.extent.width / max(maskImg.extent.width, 1)
        let sy = camImg.extent.height / max(maskImg.extent.height, 1)
        maskImg = maskImg.transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        let clearBG = CIImage(color: .clear).cropped(to: camImg.extent)
        guard let blend = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: camImg,
            kCIInputBackgroundImageKey: clearBG,
            kCIInputMaskImageKey: maskImg
        ]), let output = blend.outputImage else { return }

        guard let cgImg = ciContext.createCGImage(output, from: camImg.extent) else { return }
        let uiImg = UIImage(cgImage: cgImg)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.occlusionEnabled, self.currentMode == .ar else { return }
            self.occlusionHandView.image = uiImg
        }
    }

    private func updateVRRightEyeMirror() {
        guard isVRMode else { return }
        vrMirrorFrameCounter &+= 1
        guard vrMirrorFrameCounter % 2 == 0 else { return }
        let size = leftStage.bounds.size
        guard size.width > 10 && size.height > 10 else { return }

        let renderer = UIGraphicsImageRenderer(size: size)
        let snapshot = renderer.image { _ in
            self.leftStage.drawHierarchy(in: self.leftStage.bounds, afterScreenUpdates: false)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rightMirrorLayer.contents = snapshot.cgImage
        rightMirrorLayer.transform = CATransform3DConcat(
            CATransform3DMakeScale(vrZoom, vrZoom, 1),
            CATransform3DMakeTranslation(vrIPD * 0.5, 0, 0)
        )
        CATransaction.commit()
    }

    @objc private func syncAllWindows() {
        let viewBounds = leftStage.bounds
        guard viewBounds.width > 10, viewBounds.height > 10 else { return }

        if currentMode != .ar {
            syncGyroWindows(in: viewBounds)
            updateVRRightEyeMirror()
            return
        }

        guard let frame = arView.session.currentFrame else {
            for node in nodes.values where !node.rootView.isHidden { node.rootView.isHidden = true }
            return
        }

        let viewFromWorld = simd_inverse(frame.camera.transform)

        for (idx, id) in orderedIDs.enumerated() {
            guard let node = nodes[id] else { continue }

            // Unpinned window gently faces & follows you so you can carry it to a new wall
            if !node.isPinned && !isDraggingWindow {
                let target = anchorTransform(slotIndex: idx, relativeTo: frame.camera.transform)
                node.anchorTransform = target
            } else if node.anchor == nil {
                node.rootView.isHidden = true
                continue
            }

            let halfW = baseScreenWidthMeters * 0.5 * Float(node.scale)
            let halfH = halfW * Float(SpatialWindowNode.baseHeight / SpatialWindowNode.baseWidth)
            let localCorners: [SIMD4<Float>] = [
                SIMD4<Float>(-halfW,  halfH, 0, 1),
                SIMD4<Float>( halfW,  halfH, 0, 1),
                SIMD4<Float>( halfW, -halfH, 0, 1),
                SIMD4<Float>(-halfW, -halfH, 0, 1)
            ]

            let worldFromAnchor = node.anchorTransform
            var screenCorners: [CGPoint] = []
            screenCorners.reserveCapacity(4)
            var valid = true

            for lc in localCorners {
                let worldPt = simd_mul(worldFromAnchor, lc)
                let camPt = simd_mul(viewFromWorld, worldPt)
                if camPt.z >= -0.05 { valid = false; break }
                let p = arView.projectPoint(SCNVector3(worldPt.x, worldPt.y, worldPt.z))
                if !p.x.isFinite || !p.y.isFinite || abs(p.x) > Float(viewBounds.width * 4) || abs(p.y) > Float(viewBounds.height * 4) {
                    valid = false
                    break
                }
                screenCorners.append(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
            }

            guard valid, screenCorners.count == 4 else {
                node.rootView.isHidden = true
                continue
            }

            var targetCorners = screenCorners
            if node.lastCorners.count == 4 && node.isPinned {
                let maxDelta = zip(node.lastCorners, screenCorners)
                    .map { hypot($0.x - $1.x, $0.y - $1.y) }
                    .max() ?? 999
                if maxDelta < wakeDeadbandPoints {
                    if node.rootView.isHidden { node.rootView.isHidden = false }
                    continue
                }
                if maxDelta < smoothThresholdPoints {
                    let alpha: CGFloat = 0.72
                    targetCorners = zip(node.lastCorners, screenCorners).map { prev, curr in
                        CGPoint(x: prev.x + (curr.x - prev.x) * alpha, y: prev.y + (curr.y - prev.y) * alpha)
                    }
                }
            }

            guard let transform = computePerspectiveTransform(
                srcSize: CGSize(width: SpatialWindowNode.baseWidth, height: SpatialWindowNode.baseHeight),
                dst: targetCorners
            ), isValidTransform(transform) else {
                node.rootView.isHidden = true
                continue
            }

            node.lastCorners = targetCorners
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            node.rootView.isHidden = false
            node.rootView.layer.transform = transform
            CATransaction.commit()
        }

        updateVRRightEyeMirror()
    }

    private func syncGyroWindows(in viewBounds: CGRect) {
        let (rawYaw, rawPitch) = headTracker.relativeAngles()
        let relYaw: Float = -rawYaw
        let relPitch: Float = rawPitch

        let focal = Float(min(viewBounds.width, viewBounds.height)) * 1.15
        for node in nodes.values {
            let w = min(viewBounds.width * 0.88, 620) * min(node.scale, 1.8)
            let h = w * (SpatialWindowNode.baseHeight / SpatialWindowNode.baseWidth)
            let sx = w / SpatialWindowNode.baseWidth
            let sy = h / SpatialWindowNode.baseHeight

            let cx = node.isPinned
                ? viewBounds.midX + CGFloat((node.gyroYawOffset + relYaw) * focal)
                : viewBounds.midX
            let cy = node.isPinned
                ? viewBounds.midY * 0.90 + CGFloat((relPitch - node.gyroPitchOffset) * focal)
                : viewBounds.midY * 0.90
            let tx = cx - w * 0.5
            let ty = cy - h * 0.5

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            node.rootView.isHidden = false
            node.rootView.layer.transform = CATransform3DConcat(
                CATransform3DMakeScale(sx, sy, 1),
                CATransform3DMakeTranslation(tx, ty, 0)
            )
            CATransaction.commit()
        }
    }

    private func isValidTransform(_ t: CATransform3D) -> Bool {
        let vals: [CGFloat] = [
            t.m11, t.m12, t.m13, t.m14,
            t.m21, t.m22, t.m23, t.m24,
            t.m31, t.m32, t.m33, t.m34,
            t.m41, t.m42, t.m43, t.m44
        ]
        return vals.allSatisfy { $0.isFinite }
    }

    private func computePerspectiveTransform(srcSize: CGSize, dst: [CGPoint]) -> CATransform3D? {
        guard dst.count == 4 else { return nil }
        let src: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: srcSize.width, y: 0),
            CGPoint(x: srcSize.width, y: srcSize.height),
            CGPoint(x: 0, y: srcSize.height)
        ]

        var a = Array(repeating: Array(repeating: 0.0, count: 8), count: 8)
        var b = Array(repeating: 0.0, count: 8)

        for i in 0..<4 {
            let x = Double(src[i].x)
            let y = Double(src[i].y)
            let u = Double(dst[i].x)
            let v = Double(dst[i].y)

            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            b[2 * i] = u
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            b[2 * i + 1] = v
        }

        guard let h = solve8x8(a, b) else { return nil }

        var t = CATransform3DIdentity
        t.m11 = CGFloat(h[0]); t.m21 = CGFloat(h[1]); t.m41 = CGFloat(h[2])
        t.m12 = CGFloat(h[3]); t.m22 = CGFloat(h[4]); t.m42 = CGFloat(h[5])
        t.m14 = CGFloat(h[6]); t.m24 = CGFloat(h[7]); t.m44 = 1.0
        return t
    }

    private func solve8x8(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs
        let n = 8

        for i in 0..<n {
            var pivot = i
            for r in (i + 1)..<n {
                if abs(a[r][i]) > abs(a[pivot][i]) { pivot = r }
            }
            if abs(a[pivot][i]) < 1e-10 { return nil }
            a.swapAt(i, pivot)
            b.swapAt(i, pivot)

            let div = a[i][i]
            for c in i..<n { a[i][c] /= div }
            b[i] /= div

            for r in 0..<n where r != i {
                let factor = a[r][i]
                for c in i..<n { a[r][c] -= factor * a[i][c] }
                b[r] -= factor * b[i]
            }
        }
        return b
    }
}

struct SpatialARView: UIViewRepresentable {
    @ObservedObject var appState: AppState

    func makeUIView(context: Context) -> SpatialAREngineView {
        let view = SpatialAREngineView(frame: UIScreen.main.bounds)
        view.onNavigationState = { id, isLoading, canBack, canForward, urlStr in
            DispatchQueue.main.async {
                appState.updateNavigationState(id: id, isLoading: isLoading, canBack: canBack, canForward: canForward, urlStr: urlStr)
            }
        }
        view.onCloseWindow = { id in
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.closeWindow(id: id)
                }
            }
        }
        view.onSelectWindow = { id in
            DispatchQueue.main.async {
                appState.selectWindow(id: id)
            }
        }
        view.onTogglePin = { id in
            DispatchQueue.main.async {
                appState.toggleWindowPin(id: id)
            }
        }
        view.apply(state: appState)
        return view
    }

    func updateUIView(_ uiView: SpatialAREngineView, context: Context) {
        uiView.apply(state: appState)
    }
}