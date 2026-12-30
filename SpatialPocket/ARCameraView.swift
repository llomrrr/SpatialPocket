import SwiftUI
import ARKit
import SceneKit
import WebKit

final class SpatialAREngineView: UIView, WKNavigationDelegate {
    let arView = ARSCNView()
    let webContainer = UIView()
    let webView: WKWebView

    private var displayLink: CADisplayLink?
    private var worldAnchor: ARAnchor?
    private var lastQuad: [CGPoint]?
    private let deadbandPoints: CGFloat = 0.45
    private let screenWidthMeters: Float = 0.96
    private let baseWidth: CGFloat = 580
    private let baseHeight: CGFloat = 336

    let handTracker = HandTracker()
    var handTrackingEnabled: Bool = false
    var onOpenPalm: (() -> Void)?

    var isPinned: Bool = true
    var lastRecenter: Int = 0
    var lastNavToken: Int = -1
    var lastReload: Int = 0
    var lastBack: Int = 0
    var onURLChanged: ((String) -> Void)?

    let dimOverlay = UIView()
    private var cinemaGradient: CAGradientLayer?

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

        arView.frame = bounds
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.automaticallyUpdatesLighting = false
        arView.rendersContinuously = true
        arView.contentScaleFactor = UIScreen.main.scale
        addSubview(arView)

        dimOverlay.frame = bounds
        dimOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.backgroundColor = .clear
        addSubview(dimOverlay)

        webContainer.bounds = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
        webContainer.layer.cornerRadius = 24
        webContainer.layer.borderWidth = 1.1
        webContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.42).cgColor
        webContainer.layer.allowsEdgeAntialiasing = true
        webContainer.layer.contentsScale = UIScreen.main.scale
        webContainer.layer.minificationFilter = .trilinear
        webContainer.layer.magnificationFilter = .trilinear
        webContainer.clipsToBounds = true
        webContainer.backgroundColor = .black

        webView.frame = webContainer.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.layer.contentsScale = UIScreen.main.scale
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webContainer.addSubview(webView)
        addSubview(webContainer)

        let arConfig = ARWorldTrackingConfiguration()
        arConfig.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            arConfig.sceneReconstruction = .mesh
        }
        arConfig.worldAlignment = .gravity
        arConfig.isLightEstimationEnabled = false
        arConfig.isAutoFocusEnabled = true
        if let bestFormat = ARWorldTrackingConfiguration.supportedVideoFormats
            .sorted(by: {
                if $0.framesPerSecond != $1.framesPerSecond {
                    return $0.framesPerSecond > $1.framesPerSecond
                }
                return $0.imageResolution.width > $1.imageResolution.width
            }).first {
            arConfig.videoFormat = bestFormat
            arView.preferredFramesPerSecond = bestFormat.framesPerSecond
        } else {
            arView.preferredFramesPerSecond = 60
        }
        arView.session.run(arConfig, options: [.resetTracking, .removeExistingAnchors])

        let link = CADisplayLink(target: self, selector: #selector(syncWindowTransform))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        handTracker.onPinchDown = { [weak self] pt in self?.simulateTap(at: pt) }
        handTracker.onOpenPalm = { [weak self] in self?.onOpenPalm?() }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
        arView.session.pause()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cinemaGradient?.frame = bounds
        if !isPinned {
            applyUnpinnedCenter()
        }
    }

    private func applyUnpinnedCenter() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webContainer.isHidden = false
        webContainer.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        webContainer.layer.transform = CATransform3DIdentity
        webContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func applyEnvironment(_ mode: EnvironmentMode, dim: Double) {
        cinemaGradient?.removeFromSuperlayer()
        cinemaGradient = nil
        switch mode {
        case .passthrough:
            dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(dim)
        case .blackout:
            dimOverlay.backgroundColor = .black
        case .cinema:
            dimOverlay.backgroundColor = .black
            let grad = CAGradientLayer()
            grad.type = .radial
            grad.colors = [
                UIColor.systemIndigo.withAlphaComponent(0.35).cgColor,
                UIColor.black.cgColor
            ]
            grad.startPoint = CGPoint(x: 0.5, y: 0.5)
            grad.endPoint = CGPoint(x: 1.0, y: 1.0)
            grad.frame = dimOverlay.bounds
            dimOverlay.layer.addSublayer(grad)
            cinemaGradient = grad
        }
    }

    func recenterAnchor() {
        guard let frame = arView.session.currentFrame else { return }
        if let old = worldAnchor {
            arView.session.remove(anchor: old)
        }
        let cam = frame.camera.transform
        let camPos = simd_float3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        let forward = simd_normalize(-simd_float3(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z))

        let flatForwardRaw = simd_float3(forward.x, 0, forward.z)
        let flatForward = simd_length(flatForwardRaw) > 0.05 ? simd_normalize(flatForwardRaw) : forward
        let worldUp = simd_float3(0, 1, 0)
        let right = simd_normalize(simd_cross(flatForward, worldUp))
        let pos = camPos + forward * 1.15

        let anchorTransform = simd_float4x4(
            simd_float4(right.x, right.y, right.z, 0),
            simd_float4(worldUp.x, worldUp.y, worldUp.z, 0),
            simd_float4(-flatForward.x, -flatForward.y, -flatForward.z, 0),
            simd_float4(pos.x, pos.y, pos.z, 1)
        )
        let anchor = ARAnchor(name: "SpatialWindow", transform: anchorTransform)
        lastQuad = nil
        worldAnchor = anchor
        arView.session.add(anchor: anchor)
    }

    @objc private func syncWindowTransform() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        guard let frame = arView.session.currentFrame else { return }

        if handTrackingEnabled {
            handTracker.process(frame: frame, viewSize: bounds.size)
        }

        if worldAnchor == nil {
            recenterAnchor()
        }
        guard isPinned, let anchor = worldAnchor else {
            applyUnpinnedCenter()
            return
        }

        let model = anchor.transform
        let pos = simd_float3(model.columns.3.x, model.columns.3.y, model.columns.3.z)
        let right = simd_float3(model.columns.0.x, model.columns.0.y, model.columns.0.z)
        let up = simd_float3(model.columns.1.x, model.columns.1.y, model.columns.1.z)

        let cam = frame.camera.transform
        let camPos = simd_float3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
        let camForward = simd_normalize(-simd_float3(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z))
        if simd_dot(camForward, pos - camPos) <= 0.12 {
            webContainer.isHidden = true
            return
        }

        let hw = screenWidthMeters * 0.5
        let hh = hw * Float(baseHeight / baseWidth)

        let tl = arView.projectPoint(SCNVector3(pos - right * hw + up * hh))
        let tr = arView.projectPoint(SCNVector3(pos + right * hw + up * hh))
        let bl = arView.projectPoint(SCNVector3(pos - right * hw - up * hh))
        let br = arView.projectPoint(SCNVector3(pos + right * hw - up * hh))

        let quad: [CGPoint] = [
            CGPoint(x: CGFloat(tl.x), y: CGFloat(tl.y)),
            CGPoint(x: CGFloat(tr.x), y: CGFloat(tr.y)),
            CGPoint(x: CGFloat(br.x), y: CGFloat(br.y)),
            CGPoint(x: CGFloat(bl.x), y: CGFloat(bl.y))
        ]

        if let prev = lastQuad, prev.count == 4 {
            let maxDelta = (0..<4).map { hypot(quad[$0].x - prev[$0].x, quad[$0].y - prev[$0].y) }.max() ?? 999
            if maxDelta < deadbandPoints {
                return
            }
        }
        lastQuad = quad

        guard let matrix = Self.computePerspectiveTransform(width: baseWidth, height: baseHeight, to: quad) else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webContainer.isHidden = false
        webContainer.layer.anchorPoint = CGPoint(x: 0, y: 0)
        webContainer.layer.position = .zero
        webContainer.layer.transform = matrix
        CATransaction.commit()
    }

    private func simulateTap(at screenPoint: CGPoint) {
        let localPt = webView.convert(screenPoint, from: self)
        guard webView.bounds.contains(localPt) else { return }
        let js = """
        (function() {
            var el = document.elementFromPoint(\(localPt.x), \(localPt.y));
            if (el) { el.focus && el.focus(); el.click(); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private static func computePerspectiveTransform(width w: CGFloat, height h: CGFloat, to q: [CGPoint]) -> CATransform3D? {
        let sx: [Double] = [0, Double(w), Double(w), 0]
        let sy: [Double] = [0, 0, Double(h), Double(h)]
        let dx = q.map { Double($0.x) }
        let dy = q.map { Double($0.y) }

        var A = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            A[2*i]   = [sx[i], sy[i], 1, 0, 0, 0, -dx[i]*sx[i], -dx[i]*sy[i], dx[i]]
            A[2*i+1] = [0, 0, 0, sx[i], sy[i], 1, -dy[i]*sx[i], -dy[i]*sy[i], dy[i]]
        }

        for i in 0..<8 {
            var pivot = i
            for r in (i+1)..<8 where abs(A[r][i]) > abs(A[pivot][i]) { pivot = r }
            guard abs(A[pivot][i]) > 1e-10 else { return nil }
            A.swapAt(i, pivot)
            let div = A[i][i]
            for c in i..<9 { A[i][c] /= div }
            for r in 0..<8 where r != i {
                let factor = A[r][i]
                for c in i..<9 { A[r][c] -= factor * A[i][c] }
            }
        }

        let h11 = A[0][8], h12 = A[1][8], h13 = A[2][8]
        let h21 = A[3][8], h22 = A[4][8], h23 = A[5][8]
        let h31 = A[6][8], h32 = A[7][8]

        var t = CATransform3DIdentity
        t.m11 = CGFloat(h11); t.m12 = CGFloat(h21); t.m13 = 0; t.m14 = CGFloat(h31)
        t.m21 = CGFloat(h12); t.m22 = CGFloat(h22); t.m23 = 0; t.m24 = CGFloat(h32)
        t.m31 = 0;            t.m32 = 0;            t.m33 = 1; t.m34 = 0
        t.m41 = CGFloat(h13); t.m42 = CGFloat(h23); t.m43 = 0; t.m44 = 1
        return t
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let scheme = navigationAction.request.url?.scheme?.lowercased(),
           scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url?.absoluteString {
            onURLChanged?(url)
        }
    }
}

struct SpatialARView: UIViewRepresentable {
    var urlString: String
    var navigationToken: Int
    var reloadTrigger: Int
    var backTrigger: Int
    var recenterTrigger: Int
    var isPinned: Bool
    var handTrackingEnabled: Bool
    var environmentMode: EnvironmentMode
    var immersionDim: Double
    var handTracker: HandTracker
    var onURLChanged: (String) -> Void
    var onOpenPalm: () -> Void

    func makeUIView(context: Context) -> SpatialAREngineView {
        let view = SpatialAREngineView(frame: .zero)
        view.onURLChanged = onURLChanged
        view.onOpenPalm = onOpenPalm
        view.lastNavToken = navigationToken
        if let url = URL(string: urlString) {
            view.webView.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ uiView: SpatialAREngineView, context: Context) {
        uiView.isPinned = isPinned
        uiView.handTrackingEnabled = handTrackingEnabled
        uiView.onOpenPalm = onOpenPalm
        uiView.applyEnvironment(environmentMode, dim: immersionDim)

        if handTrackingEnabled {
            handTracker.cursorPoint = uiView.handTracker.cursorPoint
            handTracker.isPinching = uiView.handTracker.isPinching
            handTracker.isHandVisible = uiView.handTracker.isHandVisible
        } else {
            handTracker.isHandVisible = false
        }

        if uiView.lastRecenter != recenterTrigger {
            uiView.lastRecenter = recenterTrigger
            uiView.recenterAnchor()
        }
        if uiView.lastNavToken != navigationToken, let url = URL(string: urlString) {
            uiView.lastNavToken = navigationToken
            uiView.webView.load(URLRequest(url: url))
        }
        if uiView.lastReload != reloadTrigger {
            uiView.lastReload = reloadTrigger
            uiView.webView.reload()
        }
        if uiView.lastBack != backTrigger {
            uiView.lastBack = backTrigger
            if uiView.webView.canGoBack { uiView.webView.goBack() }
        }
    }
}
