import SwiftUI
import ARKit
import SceneKit
import WebKit

final class SpatialAREngineView: UIView, ARSessionDelegate, WKNavigationDelegate {
    let arView = ARSCNView()
    let webContainer = UIView()
    let webView: WKWebView

    private var worldAnchor: ARAnchor?
    private let screenWidthMeters: Float = 0.96
    private let baseWidth: CGFloat = 580
    private let baseHeight: CGFloat = 336

    var isPinned: Bool = true
    var lastRecenter: Int = 0
    var lastURL: String = ""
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

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)

        // 1. ARSCNView
        arView.frame = bounds
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.automaticallyUpdatesLighting = false
        arView.rendersContinuously = true
        arView.session.delegate = self
        addSubview(arView)

        // 2. Environment isolation overlay
        dimOverlay.frame = bounds
        dimOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.backgroundColor = .clear
        addSubview(dimOverlay)

        // 3. Hardware-accelerated native WKWebView container in UIKit
        webContainer.bounds = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
        webContainer.layer.cornerRadius = 18
        webContainer.layer.borderWidth = 1.4
        webContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.55).cgColor
        webContainer.clipsToBounds = true
        webContainer.backgroundColor = .black

        webView.frame = webContainer.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webContainer.addSubview(webView)
        addSubview(webContainer)

        // Start ARKit World Tracking + LiDAR + Highest FPS (60fps on iPhone Pro)
        let arConfig = ARWorldTrackingConfiguration()
        arConfig.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            arConfig.sceneReconstruction = .mesh
        }
        arConfig.worldAlignment = .gravity
        if let bestFormat = ARWorldTrackingConfiguration.supportedVideoFormats
            .sorted(by: {
                if $0.framesPerSecond != $1.framesPerSecond {
                    return $0.framesPerSecond > $1.framesPerSecond
                }
                return $0.imageResolution.width > $1.imageResolution.width
            }).first {
            arConfig.videoFormat = bestFormat
            arView.preferredFramesPerSecond = bestFormat.framesPerSecond
        }
        arView.session.run(arConfig, options: [.resetTracking, .removeExistingAnchors])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        cinemaGradient?.frame = bounds
        if !isPinned {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webContainer.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            webContainer.layer.transform = CATransform3DIdentity
            webContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }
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
        worldAnchor = anchor
        arView.session.add(anchor: anchor)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if worldAnchor == nil {
            recenterAnchor()
        }
        guard isPinned, let anchor = worldAnchor else {
            DispatchQueue.main.async {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.webContainer.isHidden = false
                self.webContainer.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                self.webContainer.layer.transform = CATransform3DIdentity
                self.webContainer.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
                CATransaction.commit()
            }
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
            DispatchQueue.main.async { self.webContainer.isHidden = true }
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

        guard let matrix = Self.computePerspectiveTransform(width: baseWidth, height: baseHeight, to: quad) else { return }

        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.webContainer.isHidden = false
            self.webContainer.layer.anchorPoint = CGPoint(x: 0, y: 0)
            self.webContainer.layer.position = .zero
            self.webContainer.layer.transform = matrix
            CATransaction.commit()
        }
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
            lastURL = url
            onURLChanged?(url)
        }
    }
}

struct SpatialARView: UIViewRepresentable {
    var urlString: String
    var reloadTrigger: Int
    var backTrigger: Int
    var recenterTrigger: Int
    var isPinned: Bool
    var environmentMode: EnvironmentMode
    var immersionDim: Double
    var onURLChanged: (String) -> Void

    func makeUIView(context: Context) -> SpatialAREngineView {
        let view = SpatialAREngineView(frame: .zero)
        view.onURLChanged = onURLChanged
        view.lastURL = urlString
        if let url = URL(string: urlString) {
            view.webView.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ uiView: SpatialAREngineView, context: Context) {
        uiView.isPinned = isPinned
        uiView.applyEnvironment(environmentMode, dim: immersionDim)

        if uiView.lastRecenter != recenterTrigger {
            uiView.lastRecenter = recenterTrigger
            uiView.recenterAnchor()
        }
        if uiView.lastURL != urlString, let url = URL(string: urlString) {
            uiView.lastURL = urlString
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
