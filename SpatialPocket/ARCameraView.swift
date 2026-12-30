import SwiftUI
import UIKit
import ARKit
import SceneKit
import WebKit
import simd

final class SpatialAREngineView: UIView, ARSessionDelegate, WKNavigationDelegate, WKUIDelegate {
    private let arView = ARSCNView(frame: .zero)
    private let dimOverlay = UIView(frame: .zero)
    private let cinemaGradient = CAGradientLayer()
    private let webContainer = UIView(frame: .zero)
    private let webView: WKWebView

    private var displayLink: CADisplayLink?
    private var windowAnchor: ARAnchor?
    private var isPinned: Bool = true
    private var handTrackingEnabled: Bool = false
    private weak var handTracker: HandTracker?

    private let baseWidth: CGFloat = 580
    private let baseHeight: CGFloat = 336
    private let screenWidthMeters: Float = 0.96
    private let deadbandPoints: CGFloat = 0.45

    private var lastCorners: [CGPoint] = []
    private var lastNavigationToken: Int = -1
    private var lastRecenterTrigger: Int = 0
    private var lastBackTrigger: Int = 0
    private var lastForwardTrigger: Int = 0
    private var lastReloadTrigger: Int = 0
    private var hasPlacedInitialAnchor = false
    private var sessionStarted = false

    var onNavigationState: ((Bool, Bool, Bool, String?) -> Void)?
    var onOpenPalm: (() -> Void)?

    override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.isElementFullscreenEnabled = true

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)

        backgroundColor = .black
        clipsToBounds = true

        arView.backgroundColor = .black
        arView.clipsToBounds = true
        arView.autoenablesDefaultLighting = false
        arView.automaticallyUpdatesLighting = false
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.session.delegate = self
        addSubview(arView)

        dimOverlay.backgroundColor = .clear
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cinemaGradient.type = .radial
        cinemaGradient.colors = [
            UIColor(red: 0.08, green: 0.09, blue: 0.22, alpha: 0.92).cgColor,
            UIColor(red: 0.02, green: 0.02, blue: 0.06, alpha: 0.98).cgColor
        ]
        cinemaGradient.startPoint = CGPoint(x: 0.5, y: 0.45)
        cinemaGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        cinemaGradient.isHidden = true
        dimOverlay.layer.addSublayer(cinemaGradient)
        addSubview(dimOverlay)

        webContainer.backgroundColor = UIColor(white: 0.08, alpha: 0.95)
        webContainer.clipsToBounds = true
        webContainer.layer.anchorPoint = .zero
        webContainer.layer.position = .zero
        webContainer.bounds = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
        webContainer.layer.cornerRadius = 24
        webContainer.layer.borderWidth = 1.1
        webContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.42).cgColor
        webContainer.layer.minificationFilter = .trilinear
        webContainer.layer.magnificationFilter = .trilinear
        webContainer.layer.contentsScale = UIScreen.main.scale
        webContainer.isHidden = true

        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.frame = webContainer.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webContainer.addSubview(webView)
        addSubview(webContainer)

        startDisplayLink()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopDisplayLink()
        arView.session.pause()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        arView.frame = bounds
        dimOverlay.frame = bounds
        cinemaGradient.frame = dimOverlay.bounds

        if !sessionStarted && bounds.width > 10 && bounds.height > 10 {
            startARSession()
        }
    }

    func attach(handTracker: HandTracker) {
        self.handTracker = handTracker
        handTracker.onPinchTap = { [weak self] normPoint in
            self?.performHandTap(atNormalized: normPoint)
        }
        handTracker.onOpenPalm = { [weak self] in
            self?.onOpenPalm?()
        }
    }

    private func startARSession() {
        guard ARWorldTrackingConfiguration.isSupported else { return }
        sessionStarted = true

        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.isLightEstimationEnabled = false
        config.isAutoFocusEnabled = true

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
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

    private func startDisplayLink() {
        stopDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(syncWindowTransform))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func apply(state: AppState) {
        self.isPinned = state.isPinned
        self.handTrackingEnabled = state.handTrackingEnabled
        if !handTrackingEnabled {
            handTracker?.reset()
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

        if state.navigationToken != lastNavigationToken {
            lastNavigationToken = state.navigationToken
            if let url = URL(string: state.activeTab.urlString) {
                webView.load(URLRequest(url: url))
            }
        }

        if state.recenterTrigger != lastRecenterTrigger {
            lastRecenterTrigger = state.recenterTrigger
            recenterAnchor()
        }

        if state.backTrigger != lastBackTrigger {
            lastBackTrigger = state.backTrigger
            if webView.canGoBack { webView.goBack() }
        }

        if state.forwardTrigger != lastForwardTrigger {
            lastForwardTrigger = state.forwardTrigger
            if webView.canGoForward { webView.goForward() }
        }

        if state.reloadTrigger != lastReloadTrigger {
            lastReloadTrigger = state.reloadTrigger
            webView.reload()
        }
    }

    private func recenterAnchor() {
        guard let frame = arView.session.currentFrame else { return }
        if let old = windowAnchor {
            arView.session.remove(anchor: old)
            windowAnchor = nil
        }

        let camTransform = frame.camera.transform
        var translation = matrix_identity_float4x4
        translation.columns.3.z = -1.25
        let target = simd_mul(camTransform, translation)

        let anchor = ARAnchor(name: "SpatialWindow", transform: target)
        arView.session.add(anchor: anchor)
        windowAnchor = anchor
        lastCorners.removeAll()
        hasPlacedInitialAnchor = true
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if !hasPlacedInitialAnchor {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.hasPlacedInitialAnchor else { return }
                self.recenterAnchor()
            }
        }

        if handTrackingEnabled {
            handTracker?.process(pixelBuffer: frame.capturedImage)
        }
    }

    @objc private func syncWindowTransform() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        guard let frame = arView.session.currentFrame else {
            if !webContainer.isHidden { webContainer.isHidden = true }
            return
        }

        if !isPinned {
            let w = min(bounds.width * 0.90, 560)
            let h = w * (baseHeight / baseWidth)
            let sx = w / baseWidth
            let sy = h / baseHeight
            let tx = (bounds.width - w) * 0.5
            let ty = (bounds.height - h) * 0.44
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webContainer.isHidden = false
            webContainer.layer.transform = CATransform3DConcat(
                CATransform3DMakeScale(sx, sy, 1),
                CATransform3DMakeTranslation(tx, ty, 0)
            )
            CATransaction.commit()
            return
        }

        guard let anchor = windowAnchor else {
            webContainer.isHidden = true
            return
        }

        let halfW = screenWidthMeters * 0.5
        let halfH = halfW * Float(baseHeight / baseWidth)
        let localCorners: [SIMD4<Float>] = [
            SIMD4<Float>(-halfW,  halfH, 0, 1),
            SIMD4<Float>( halfW,  halfH, 0, 1),
            SIMD4<Float>( halfW, -halfH, 0, 1),
            SIMD4<Float>(-halfW, -halfH, 0, 1)
        ]

        let worldFromAnchor = anchor.transform
        let viewFromWorld = simd_inverse(frame.camera.transform)
        var screenCorners: [CGPoint] = []
        screenCorners.reserveCapacity(4)

        for lc in localCorners {
            let worldPt = simd_mul(worldFromAnchor, lc)
            let camPt = simd_mul(viewFromWorld, worldPt)
            if camPt.z >= -0.05 {
                webContainer.isHidden = true
                return
            }
            let p = arView.projectPoint(SCNVector3(worldPt.x, worldPt.y, worldPt.z))
            if !p.x.isFinite || !p.y.isFinite {
                webContainer.isHidden = true
                return
            }
            screenCorners.append(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
        }

        // Skip crazy projections so the web view can never swallow the screen
        for c in screenCorners {
            if abs(c.x) > bounds.width * 4 || abs(c.y) > bounds.height * 4 {
                webContainer.isHidden = true
                return
            }
        }

        if lastCorners.count == 4 {
            let maxDelta = zip(lastCorners, screenCorners)
                .map { hypot($0.x - $1.x, $0.y - $1.y) }
                .max() ?? 999
            if maxDelta < deadbandPoints {
                if webContainer.isHidden { webContainer.isHidden = false }
                return
            }
        }

        guard let transform = computePerspectiveTransform(
            srcSize: CGSize(width: baseWidth, height: baseHeight),
            dst: screenCorners
        ), isValidTransform(transform) else {
            webContainer.isHidden = true
            return
        }

        lastCorners = screenCorners
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webContainer.isHidden = false
        webContainer.layer.transform = transform
        CATransaction.commit()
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
                if abs(a[r][i]) > abs(a[pivot][i]) {
                    pivot = r
                }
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

    private func performHandTap(atNormalized norm: CGPoint) {
        let screenPoint = CGPoint(x: norm.x * bounds.width, y: norm.y * bounds.height)
        let localPoint = webView.convert(screenPoint, from: self)
        guard webView.bounds.contains(localPoint) else { return }

        let js = """
        (function() {
            var el = document.elementFromPoint(\(localPoint.x), \(localPoint.y));
            if (el) { el.click(); el.focus(); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onNavigationState?(true, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onNavigationState?(false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onNavigationState?(false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    // MARK: - WKUIDelegate
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

struct SpatialARView: UIViewRepresentable {
    @ObservedObject var appState: AppState
    @ObservedObject var handTracker: HandTracker

    func makeUIView(context: Context) -> SpatialAREngineView {
        let view = SpatialAREngineView(frame: UIScreen.main.bounds)
        view.attach(handTracker: handTracker)
        view.onNavigationState = { isLoading, canBack, canForward, urlStr in
            DispatchQueue.main.async {
                appState.isLoading = isLoading
                appState.canGoBack = canBack
                appState.canGoForward = canForward
                if let urlStr = urlStr, !urlStr.isEmpty {
                    appState.urlInput = urlStr
                }
            }
        }
        view.onOpenPalm = {
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    appState.showLauncher.toggle()
                }
            }
        }
        view.apply(state: appState)
        return view
    }

    func updateUIView(_ uiView: SpatialAREngineView, context: Context) {
        uiView.apply(state: appState)
    }
}