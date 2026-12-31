import SwiftUI
import UIKit
import ARKit
import RealityKit
import SceneKit
import CoreMotion
import WebKit
import QuartzCore

enum URLPolicy {
    static let blocked: Set<String> = ["youtube", "vnd.youtube", "nflx", "itms-apps", "itms-appss", "tel", "mailto", "sms"]
    static func isAllowed(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        let s = (url.scheme ?? "").lowercased()
        if blocked.contains(s) { return false }
        return s == "http" || s == "https" || s == "about" || s == "data" || s == "blob"
    }
}

final class HeadRotationTracker {
    private let manager = CMMotionManager()
    private var refLook: simd_float3?
    private(set) var yawOffset: Float = 0
    private(set) var pitchOffset: Float = 0
    func start() {
        guard !manager.isDeviceMotionActive, manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }
    func stop() { manager.stopDeviceMotionUpdates(); refLook = nil; yawOffset = 0; pitchOffset = 0 }
    func recenter() {
        if let m = manager.deviceMotion?.attitude.rotationMatrix {
            refLook = simd_float3(Float(-m.m31), Float(-m.m32), Float(-m.m33))
        } else { refLook = nil }
        yawOffset = 0; pitchOffset = 0
    }
    func update() {
        guard let m = manager.deviceMotion?.attitude.rotationMatrix else { return }
        let cur = simd_normalize(simd_float3(Float(-m.m31), Float(-m.m32), Float(-m.m33)))
        if refLook == nil { refLook = cur; return }
        guard let ref = refLook else { return }
        var dy = atan2(cur.x, cur.y) - atan2(ref.x, ref.y)
        while dy > .pi { dy -= 2 * .pi }
        while dy < -.pi { dy += 2 * .pi }
        yawOffset = dy
        pitchOffset = asin(max(-1, min(1, cur.z))) - asin(max(-1, min(1, ref.z)))
    }
}

@MainActor enum Cinema360Builder {
    static func loadEnvironmentImage() -> UIImage {
        if let d = try? Data(contentsOf: AppState.cinemaCustomURL), let i = UIImage(data: d) { return i }
        let w: CGFloat = 1024, h: CGFloat = 512
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { ctx in
            let cg = ctx.cgContext
            let sky = [UIColor(red: 0.05, green: 0.34, blue: 0.68, alpha: 1).cgColor,
                       UIColor(red: 0.14, green: 0.54, blue: 0.86, alpha: 1).cgColor,
                       UIColor(red: 0.58, green: 0.80, blue: 0.94, alpha: 1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sky, locations: [0, 0.65, 1]) {
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h * 0.54), options: [])
            }
            let sun = [UIColor(white: 1, alpha: 0.95).cgColor,
                       UIColor(red: 1, green: 0.95, blue: 0.82, alpha: 0.45).cgColor,
                       UIColor(white: 1, alpha: 0).cgColor] as CFArray
            if let sg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sun, locations: [0, 0.25, 1]) {
                let c = CGPoint(x: w * 0.72, y: h * 0.22)
                cg.drawRadialGradient(sg, startCenter: c, startRadius: 4, endCenter: c, endRadius: 110, options: [])
            }
            let gnd = [UIColor(red: 0.58, green: 0.43, blue: 0.31, alpha: 1).cgColor,
                       UIColor(red: 0.45, green: 0.33, blue: 0.23, alpha: 1).cgColor,
                       UIColor(red: 0.29, green: 0.22, blue: 0.16, alpha: 1).cgColor] as CFArray
            if let gg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gnd, locations: [0, 0.45, 1]) {
                cg.drawLinearGradient(gg, start: CGPoint(x: 0, y: h * 0.5), end: CGPoint(x: 0, y: h), options: [])
            }
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 0, y: h * 0.52))
            for (px, py) in [(0.06,0.44),(0.14,0.47),(0.22,0.42),(0.30,0.41),(0.42,0.48),(0.52,0.41),(0.68,0.43),(0.82,0.39),(0.92,0.42),(1.0,0.52)] {
                p.addLine(to: CGPoint(x: CGFloat(w)*px, y: CGFloat(h)*py))
            }
            p.addLine(to: CGPoint(x: w, y: h*0.55)); p.addLine(to: CGPoint(x: 0, y: h*0.55)); p.close()
            UIColor(red: 0.52, green: 0.32, blue: 0.22, alpha: 1).setFill(); p.fill()
            for (x,y,pw,ph) in [(0.14,0.39,0.08,0.16),(0.38,0.36,0.055,0.19),(0.61,0.41,0.075,0.15),(0.86,0.37,0.08,0.18)] {
                let r = CGRect(x: CGFloat(w)*x, y: CGFloat(h)*y, width: CGFloat(w)*pw, height: CGFloat(h)*ph)
                UIColor(red: 0.46, green: 0.27, blue: 0.18, alpha: 1).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 8).fill()
            }
            UIColor(white: 0.94, alpha: 0.88).setFill()
            for sp in [CGRect(x:40,y:310,width:220,height:34),CGRect(x:290,y:345,width:170,height:28),
                       CGRect(x:520,y:300,width:260,height:42),CGRect(x:780,y:335,width:200,height:30),
                       CGRect(x:120,y:400,width:310,height:48),CGRect(x:580,y:390,width:290,height:42)] {
                UIBezierPath(ovalIn: sp).fill()
            }
        }
    }
}

final class BlackFloorView: UIView {
    private let gridLayer = CAShapeLayer()
    private let glowLayer = CAGradientLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black; isUserInteractionEnabled = false
        glowLayer.type = .radial
        glowLayer.colors = [UIColor(white: 1, alpha: 0.24).cgColor, UIColor(white: 1, alpha: 0.06).cgColor, UIColor.clear.cgColor]
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5); glowLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glowLayer)
        gridLayer.strokeColor = UIColor(white: 1, alpha: 0.14).cgColor
        gridLayer.fillColor = UIColor.clear.cgColor; gridLayer.lineWidth = 1.0
        layer.addSublayer(gridLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height, hy = h * 0.58
        glowLayer.frame = CGRect(x: w * 0.12, y: hy - 40, width: w * 0.76, height: h * 0.36)
        let path = UIBezierPath()
        for i in 0...8 {
            let y = hy + pow(CGFloat(i)/8.0, 1.7) * (h - hy)
            path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y))
        }
        let cx = w * 0.5
        for j in -5...5 {
            path.move(to: CGPoint(x: cx + CGFloat(j)*18, y: hy))
            path.addLine(to: CGPoint(x: cx + CGFloat(j)*(w/8.0)*1.4, y: h))
        }
        gridLayer.path = path.cgPath
    }
}

final class CornerArcResizeHandle: UIView {
    private let arc = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .clear
        arc.fillColor = UIColor.clear.cgColor; arc.strokeColor = UIColor(white: 1, alpha: 0.72).cgColor
        arc.lineWidth = 4.0; arc.lineCap = .round; layer.addSublayer(arc)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hov(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        arc.path = UIBezierPath(arcCenter: CGPoint(x: bounds.width - 28, y: bounds.height - 28),
                                radius: 20, startAngle: 0.08, endAngle: .pi * 0.46, clockwise: true).cgPath
    }
    @objc private func hov(_ g: UIHoverGestureRecognizer) {
        let on = g.state == .began || g.state == .changed
        arc.strokeColor = on ? UIColor.systemCyan.cgColor : UIColor(white: 1, alpha: 0.72).cgColor
        arc.lineWidth = on ? 5.2 : 4.0
    }
}

final class FloatingDragPill: UIView {
    private let bar = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .clear
        bar.backgroundColor = UIColor(white: 1, alpha: 0.85); bar.layer.cornerRadius = 2.5
        bar.isUserInteractionEnabled = false; addSubview(bar)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hov(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: (bounds.width - 110)*0.5, y: (bounds.height - 5)*0.5, width: 110, height: 5)
    }
    func setState(highlighted: Bool, wallSnapped: Bool) {
        bar.backgroundColor = wallSnapped ? .systemCyan : (highlighted ? .white : UIColor(white: 1, alpha: 0.85))
    }
    @objc private func hov(_ g: UIHoverGestureRecognizer) {
        setState(highlighted: g.state == .began || g.state == .changed, wallSnapped: false)
    }
}

func computeHomography(from src: [CGPoint], to dst: [CGPoint]) -> CATransform3D? {
    guard src.count == 4, dst.count == 4 else { return nil }
    var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
    for i in 0..<4 {
        let sx = Double(src[i].x), sy = Double(src[i].y), dx = Double(dst[i].x), dy = Double(dst[i].y)
        a[2*i]   = [sx, sy, 1, 0, 0, 0, -dx*sx, -dx*sy, dx]
        a[2*i+1] = [0, 0, 0, sx, sy, 1, -dy*sx, -dy*sy, dy]
    }
    for i in 0..<8 {
        var piv = i
        for r in (i+1)..<8 { if abs(a[r][i]) > abs(a[piv][i]) { piv = r } }
        if abs(a[piv][i]) < 1e-10 { return nil }
        a.swapAt(i, piv)
        let div = a[i][i]; for c in i..<9 { a[i][c] /= div }
        for r in 0..<8 where r != i { let f = a[r][i]; for c in i..<9 { a[r][c] -= f * a[i][c] } }
    }
    var t = CATransform3DIdentity
    t.m11 = CGFloat(a[0][8]); t.m12 = CGFloat(a[3][8]); t.m14 = CGFloat(a[6][8])
    t.m21 = CGFloat(a[1][8]); t.m22 = CGFloat(a[4][8]); t.m24 = CGFloat(a[7][8])
    t.m41 = CGFloat(a[2][8]); t.m42 = CGFloat(a[5][8]); t.m44 = 1
    let vals = [t.m11, t.m12, t.m14, t.m21, t.m22, t.m24, t.m41, t.m42]
    return vals.contains(where: { !$0.isFinite }) ? nil : t
}

final class SpatialWindowNode: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let id: UUID
    let baseWidth: CGFloat = 1024
    let screenHeight: CGFloat = 576
    let barSpaceBelow: CGFloat = 42
    var baseHeight: CGFloat { screenHeight + barSpaceBelow }

    var physicalWidth: Float = 1.15
    var physicalHeight: Float = 0.65
    var preFullscreenWidth: Float = 1.15
    var isVideoFullscreen: Bool = false
    var worldTransform: simd_float4x4 = matrix_identity_float4x4
    var anchor: ARAnchor?
    var lastCorners: [CGPoint] = []
    var lastLoadedToken: Int = 0
    var isWallSnapped: Bool = false
    var virtualYawOffset: Float = 0
    var virtualPitchOffset: Float = 0
    var virtualDistance: Float = 2.0

    let rootView = UIView()
    let container = UIView()
    let webView: WKWebView
    let dragPill = FloatingDragPill()
    let closeButton = UIButton(type: .system)
    let resizeHandle = CornerArcResizeHandle()

    var onClose: ((UUID) -> Void)?
    var onMetaUpdate: ((UUID, Bool, Bool, Bool, String?) -> Void)?

    // Fixed YouTube + HTML5 Fullscreen shim (CSS + native expand + button intercept)
    private static let fullscreenShim = """
    (function(){
      if (window.__spFS) return; window.__spFS = true;
      const css = `
        html.sp-fs, html.sp-fs body { overflow:hidden !important; background:#000 !important; margin:0 !important; padding:0 !important; }
        html.sp-fs #masthead-container, html.sp-fs ytd-mini-guide-renderer, html.sp-fs #secondary, html.sp-fs #below, html.sp-fs #comments { display:none !important; }
        html.sp-fs #movie_player, html.sp-fs .html5-video-player { position:fixed !important; inset:0 !important; width:100vw !important; height:100vh !important; max-width:100vw !important; max-height:100vh !important; z-index:2147483646 !important; background:#000 !important; }
        html.sp-fs video.html5-main-video { width:100vw !important; height:100vh !important; left:0 !important; top:0 !important; object-fit:contain !important; }
      `;
      function injectCSS(){
        if (document.getElementById('sp-fs-style')) return;
        const s = document.createElement('style'); s.id = 'sp-fs-style'; s.textContent = css;
        (document.head || document.documentElement).appendChild(s);
      }
      injectCSS();
      document.addEventListener('DOMContentLoaded', injectCSS);
      function post(m){ try{ window.webkit.messageHandlers.spatialFullscreen.postMessage(m); }catch(e){} }
      function setFS(on){
        injectCSS();
        document.documentElement.classList.toggle('sp-fs', on);
        window.dispatchEvent(new Event('resize'));
        post(on ? 'enter' : 'exit');
      }
      function toggleFS(){ setFS(!document.documentElement.classList.contains('sp-fs')); }
      Object.defineProperty(document,'fullscreenEnabled',{get:()=>true, configurable:true});
      Object.defineProperty(document,'webkitFullscreenEnabled',{get:()=>true, configurable:true});
      Object.defineProperty(document,'fullscreenElement',{get:()=>document.documentElement.classList.contains('sp-fs')?document.documentElement:null, configurable:true});
      Element.prototype.requestFullscreen = function(){ setFS(true); return Promise.resolve(); };
      Element.prototype.webkitRequestFullscreen = function(){ setFS(true); };
      HTMLVideoElement.prototype.webkitEnterFullscreen = function(){ setFS(true); };
      HTMLVideoElement.prototype.webkitEnterFullScreen = function(){ setFS(true); };
      document.exitFullscreen = function(){ setFS(false); return Promise.resolve(); };
      document.webkitExitFullscreen = function(){ setFS(false); };
      document.addEventListener('click', function(e){
        const btn = e.target && e.target.closest && e.target.closest('.ytp-fullscreen-button, [aria-label*="Full screen" i], [title*="Full screen" i], [aria-label*="Exit full screen" i]');
        if (btn) { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); toggleFS(); }
      }, true);
    })();
    """

    init(item: SpatialWindowItem) {
        self.id = item.id
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.fullscreenShim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 576), configuration: cfg)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.isOpaque = true; wv.backgroundColor = .black
        wv.layer.magnificationFilter = .trilinear
        wv.layer.minificationFilter = .trilinear
        self.webView = wv
        super.init()

        ucc.add(self, name: "spatialFullscreen")
        wv.navigationDelegate = self; wv.uiDelegate = self

        let sc = UIScreen.main.scale
        rootView.frame = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
        rootView.layer.anchorPoint = .zero; rootView.backgroundColor = .clear
        rootView.clipsToBounds = false; rootView.isHidden = true; rootView.layer.contentsScale = sc
        rootView.layer.shadowColor = UIColor.black.cgColor
        rootView.layer.shadowOpacity = 0.55; rootView.layer.shadowRadius = 28
        rootView.layer.shadowOffset = CGSize(width: 0, height: 14)

        container.frame = CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight)
        container.layer.cornerRadius = 28; container.clipsToBounds = true
        container.backgroundColor = .black
        container.layer.borderWidth = 0.8
        container.layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
        container.layer.contentsScale = sc

        webView.frame = container.bounds
        container.addSubview(webView)
        resizeHandle.frame = CGRect(x: baseWidth - 78, y: screenHeight - 78, width: 78, height: 78)
        container.addSubview(resizeHandle)

        dragPill.frame = CGRect(x: (baseWidth - 180)*0.5, y: screenHeight + 4, width: 180, height: 34)
        closeButton.frame = CGRect(x: dragPill.frame.minX - 46, y: screenHeight + 5, width: 32, height: 32)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor(white: 0.14, alpha: 0.78)
        closeButton.layer.cornerRadius = 16
        closeButton.layer.borderWidth = 0.6
        closeButton.layer.borderColor = UIColor(white: 1, alpha: 0.22).cgColor
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        rootView.addSubview(container); rootView.addSubview(dragPill); rootView.addSubview(closeButton)
        loadIfNeeded(item: item)
    }

    deinit { webView.configuration.userContentController.removeScriptMessageHandler(forName: "spatialFullscreen") }

    func updateShadowForMode(_ mode: EnvironmentMode, wallSnapped: Bool) {
        if mode == .black {
            rootView.layer.shadowColor = UIColor.white.cgColor
            rootView.layer.shadowOpacity = 0.34; rootView.layer.shadowRadius = 40
            rootView.layer.shadowOffset = CGSize(width: 0, height: 8)
            container.layer.borderColor = UIColor(white: 1, alpha: 0.28).cgColor
        } else {
            rootView.layer.shadowColor = UIColor.black.cgColor
            rootView.layer.shadowOpacity = wallSnapped ? 0.65 : 0.55
            rootView.layer.shadowRadius = wallSnapped ? 18 : 28
            rootView.layer.shadowOffset = CGSize(width: 0, height: wallSnapped ? 6 : 14)
            container.layer.borderColor = UIColor(white: 1, alpha: 0.15).cgColor
        }
    }

    func loadIfNeeded(item: SpatialWindowItem) {
        guard lastLoadedToken != item.navigationToken, let url = URL(string: item.urlString) else { return }
        lastLoadedToken = item.navigationToken
        webView.load(URLRequest(url: url))
    }

    @objc private func handleClose() { onClose?(id) }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "spatialFullscreen", let action = message.body as? String else { return }
        if action == "enter" && !isVideoFullscreen {
            isVideoFullscreen = true; preFullscreenWidth = physicalWidth
            physicalWidth = min(2.4, physicalWidth * 1.55)
            physicalHeight = physicalWidth * (9.0 / 16.0)
        } else if action == "exit" && isVideoFullscreen {
            isVideoFullscreen = false
            physicalWidth = preFullscreenWidth
            physicalHeight = physicalWidth * (9.0 / 16.0)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(URLPolicy.isAllowed(navigationAction.request.url) ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, URLPolicy.isAllowed(navigationAction.request.url) { webView.load(navigationAction.request) }
        return nil
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onMetaUpdate?(id, true, webView.canGoBack, webView.canGoForward, nil)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onMetaUpdate?(id, false, webView.canGoBack, webView.canGoForward, webView.title)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        onMetaUpdate?(id, false, webView.canGoBack, webView.canGoForward, nil)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        onMetaUpdate?(id, false, webView.canGoBack, webView.canGoForward, nil)
    }
}

final class SpatialAREngineView: UIView, ARSessionDelegate {
    private let arView = ARView(frame: .zero)
    private let blackFloor = BlackFloorView()
    private let cinemaView = SCNView()
    private let cinemaCameraNode = SCNNode()
    private let cinemaSphereNode = SCNNode()
    private let leftStage = UIView()
    private let rightMirrorView = UIImageView()
    private let leftVignette = CAShapeLayer()
    private let rightVignette = CAShapeLayer()
    private let headTracker = HeadRotationTracker()
    private var displayLink: CADisplayLink?
    private var nodes: [UUID: SpatialWindowNode] = [:]
    private var activeNodeID: UUID?
    private var lastMode: EnvironmentMode = .ar
    private var lastCinemaToken: Int = -1
    private var lastRecenter = 0, lastVRRecenter = 0, lastBack = 0, lastForward = 0, lastReload = 0
    private var arRunning = false
    private var dragNodeID: UUID?
    private var resizeNodeID: UUID?
    private var resizeStartWidth: Float = 1.15
    private var stateRef: AppState?
    private var isVRMode = false
    private var vrIPD: Double = 0
    private var vrZoom: Double = 1.0
    private var vrLensCurve: Double = 0.35

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black; clipsToBounds = true
        leftStage.backgroundColor = .black; leftStage.clipsToBounds = true
        addSubview(leftStage)

        arView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain, .disableHDR, .disableFaceMesh, .disablePersonOcclusion]
        // Camera FPS comes from ARWorldTrackingConfiguration.videoFormat (60fps max)
        arView.session.delegate = self
        leftStage.addSubview(arView)
        leftStage.addSubview(blackFloor); blackFloor.isHidden = true

        setupCinemaScene()
        leftStage.addSubview(cinemaView); cinemaView.isHidden = true

        rightMirrorView.backgroundColor = .black; rightMirrorView.contentMode = .scaleToFill
        rightMirrorView.isHidden = true; rightMirrorView.isUserInteractionEnabled = false
        addSubview(rightMirrorView)

        [leftVignette, rightVignette].forEach {
            $0.fillRule = .evenOdd; $0.fillColor = UIColor.black.cgColor; $0.isHidden = true
            layer.addSublayer($0)
        }

        // Screen/window homography updates locked to 30 fps for max battery life
        let dl = CADisplayLink(target: self, selector: #selector(tick))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { displayLink?.invalidate(); arView.session.pause(); headTracker.stop() }

    private func setupCinemaScene() {
        let scene = SCNScene()
        let sphere = SCNSphere(radius: 18); sphere.segmentCount = 48
        let mat = SCNMaterial()
        mat.diffuse.contents = Cinema360Builder.loadEnvironmentImage()
        mat.isDoubleSided = true; mat.lightingModel = .constant
        sphere.firstMaterial = mat
        cinemaSphereNode.geometry = sphere
        cinemaSphereNode.scale = SCNVector3(-1, 1, 1)
        scene.rootNode.addChildNode(cinemaSphereNode)
        let cam = SCNCamera(); cam.fieldOfView = 72
        cinemaCameraNode.camera = cam; cinemaCameraNode.position = SCNVector3Zero
        scene.rootNode.addChildNode(cinemaCameraNode)
        cinemaView.scene = scene; cinemaView.pointOfView = cinemaCameraNode
        cinemaView.preferredFramesPerSecond = 30
        cinemaView.backgroundColor = .black; cinemaView.isUserInteractionEnabled = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        if isVRMode {
            leftStage.frame = CGRect(x: 0, y: 0, width: w * 0.5, height: h)
            rightMirrorView.frame = CGRect(x: w * 0.5, y: 0, width: w * 0.5, height: h)
            rightMirrorView.isHidden = false
            updateVignette(leftVignette, in: leftStage.frame)
            updateVignette(rightVignette, in: rightMirrorView.frame)
            leftVignette.isHidden = false; rightVignette.isHidden = false
        } else {
            leftStage.frame = bounds
            rightMirrorView.isHidden = true
            leftVignette.isHidden = true; rightVignette.isHidden = true
        }
        arView.frame = leftStage.bounds
        blackFloor.frame = leftStage.bounds
        cinemaView.frame = leftStage.bounds
    }

    private func updateVignette(_ layer: CAShapeLayer, in rect: CGRect) {
        let p = UIBezierPath(rect: rect)
        let inset = CGFloat(vrLensCurve) * 26.0
        let cr = CGFloat(vrLensCurve) * 58.0 + 18.0
        p.append(UIBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: cr))
        layer.path = p.cgPath
    }

    func apply(state: AppState) {
        stateRef = state
        activeNodeID = state.activeWindowID
        let vrChanged = isVRMode != state.isVRMode
        isVRMode = state.isVRMode; vrIPD = state.vrIPD; vrZoom = state.vrZoom; vrLensCurve = state.vrLensCurve
        if vrChanged { setNeedsLayout() }

        if lastCinemaToken != state.cinemaReloadToken {
            lastCinemaToken = state.cinemaReloadToken
            cinemaSphereNode.geometry?.firstMaterial?.diffuse.contents = Cinema360Builder.loadEnvironmentImage()
        }

        if lastMode != state.environmentMode || !arRunning && state.environmentMode == .ar {
            lastMode = state.environmentMode
            switchMode(state.environmentMode)
        }

        // Sync windows
        let validIDs = Set(state.windows.map { $0.id })
        for (id, node) in nodes where !validIDs.contains(id) {
            if let a = node.anchor { arView.session.remove(anchor: a) }
            node.rootView.removeFromSuperview(); nodes.removeValue(forKey: id)
        }
        for (idx, item) in state.windows.enumerated() {
            if let existing = nodes[item.id] {
                existing.loadIfNeeded(item: item)
                existing.updateShadowForMode(state.environmentMode, wallSnapped: existing.isWallSnapped)
            } else {
                let n = SpatialWindowNode(item: item)
                n.virtualYawOffset = Float(idx) * 0.55 - (idx == 0 ? 0 : 0.25)
                n.onClose = { [weak self] id in Task { @MainActor in self?.stateRef?.closeWindow(id: id) } }
                n.onMetaUpdate = { [weak self] id, l, b, f, t in Task { @MainActor in self?.stateRef?.updateWindowMeta(id: id, isLoading: l, canGoBack: b, canGoForward: f, title: t) } }
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
                pan.allowedScrollTypesMask = .continuous; pan.name = item.id.uuidString
                n.dragPill.addGestureRecognizer(pan)
                let rpan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
                rpan.allowedScrollTypesMask = .continuous; rpan.name = item.id.uuidString
                n.resizeHandle.addGestureRecognizer(rpan)
                n.updateShadowForMode(state.environmentMode, wallSnapped: false)
                leftStage.addSubview(n.rootView)
                nodes[item.id] = n
                if state.environmentMode == .ar { placeNodeInFrontOfCamera(n) }
            }
        }

        if lastRecenter != state.recenterTrigger { lastRecenter = state.recenterTrigger; recenterAll() }
        if lastVRRecenter != state.vrRecenterTrigger { lastVRRecenter = state.vrRecenterTrigger; headTracker.recenter(); recenterAll() }
        if let aid = activeNodeID, let n = nodes[aid] {
            if lastBack != state.backTrigger { lastBack = state.backTrigger; n.webView.goBack() }
            if lastForward != state.forwardTrigger { lastForward = state.forwardTrigger; n.webView.goForward() }
            if lastReload != state.reloadTrigger { lastReload = state.reloadTrigger; n.webView.reload() }
        }
        blackFloor.alpha = state.environmentMode == .black ? 1.0 : 0.0
    }

    private func switchMode(_ mode: EnvironmentMode) {
        if mode == .ar {
            arView.isHidden = false; blackFloor.isHidden = true; cinemaView.isHidden = true
            headTracker.stop()
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = [.vertical] // Lightweight wall detection (no heavy continuous LiDAR mesh)
            // Pick highest supported video FPS (60fps on iPhone 13 Pro Max)
            if let best = ARWorldTrackingConfiguration.supportedVideoFormats.max(by: { $0.framesPerSecond < $1.framesPerSecond }) {
                cfg.videoFormat = best
            }
            arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
            arRunning = true
            nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
        } else {
            arView.session.pause(); arRunning = false
            arView.isHidden = true
            blackFloor.isHidden = (mode != .black)
            cinemaView.isHidden = (mode != .cinema)
            nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
            headTracker.start()
        }
    }

    private func placeNodeInFrontOfCamera(_ n: SpatialWindowNode) {
        guard let f = arView.session.currentFrame else { return }
        var t = matrix_identity_float4x4; t.columns.3.z = -1.75
        n.worldTransform = simd_mul(f.camera.transform, t)
        let a = ARAnchor(transform: n.worldTransform); n.anchor = a
        arView.session.add(anchor: a)
    }

    private func recenterAll() {
        headTracker.recenter()
        for (idx, n) in nodes.values.enumerated() {
            n.virtualYawOffset = Float(idx) * 0.5; n.virtualPitchOffset = 0
            if lastMode == .ar {
                if let old = n.anchor { arView.session.remove(anchor: old) }
                n.isWallSnapped = false
                placeNodeInFrontOfCamera(n)
            }
        }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for a in anchors {
            if let n = nodes.values.first(where: { $0.anchor?.identifier == a.identifier }) {
                n.worldTransform = a.transform
            }
        }
    }

    @objc private func handleDrag(_ g: UIPanGestureRecognizer) {
        guard let idStr = g.name, let id = UUID(uuidString: idStr), let n = nodes[id] else { return }
        let pt = g.location(in: leftStage)
        if lastMode == .ar {
            guard let f = arView.session.currentFrame else { return }
            if g.state == .began { dragNodeID = id; n.dragPill.setState(highlighted: true, wallSnapped: false) }
            if g.state == .changed {
                let wallHits = arView.raycast(from: pt, allowing: .existingPlaneGeometry, alignment: .vertical)
                    + arView.raycast(from: pt, allowing: .estimatedPlane, alignment: .vertical)
                if let hit = wallHits.first {
                    let wt = wallMountedTransform(hit.worldTransform, camPos: SIMD3(f.camera.transform.columns.3.x, f.camera.transform.columns.3.y, f.camera.transform.columns.3.z))
                    n.worldTransform = wt; n.isWallSnapped = true
                    n.dragPill.setState(highlighted: true, wallSnapped: true)
                } else if let ray = arView.ray(through: pt) {
                    let pos = ray.origin + simd_normalize(ray.direction) * 1.8
                    let look = simd_normalize(SIMD3(f.camera.transform.columns.3.x, f.camera.transform.columns.3.y, f.camera.transform.columns.3.z) - pos)
                    let right = simd_normalize(simd_cross(SIMD3(0,1,0), look))
                    let up = simd_cross(look, right)
                    n.worldTransform = simd_float4x4(SIMD4(right,0), SIMD4(up,0), SIMD4(look,0), SIMD4(pos,1))
                    n.isWallSnapped = false
                    n.dragPill.setState(highlighted: true, wallSnapped: false)
                }
            }
            if g.state == .ended || g.state == .cancelled {
                dragNodeID = nil; n.dragPill.setState(highlighted: false, wallSnapped: n.isWallSnapped)
                if let old = n.anchor { arView.session.remove(anchor: old) }
                let a = ARAnchor(transform: n.worldTransform); n.anchor = a; arView.session.add(anchor: a)
                n.updateShadowForMode(lastMode, wallSnapped: n.isWallSnapped)
            }
        } else {
            let tr = g.translation(in: leftStage)
            n.virtualYawOffset += Float(tr.x) * 0.004
            n.virtualPitchOffset -= Float(tr.y) * 0.004
            g.setTranslation(.zero, in: leftStage)
        }
    }

    private func wallMountedTransform(_ hit: simd_float4x4, camPos: SIMD3<Float>) -> simd_float4x4 {
        let pos = SIMD3(hit.columns.3.x, hit.columns.3.y, hit.columns.3.z)
        var normal = simd_normalize(SIMD3(hit.columns.1.x, 0, hit.columns.1.z))
        if simd_dot(normal, camPos - pos) < 0 { normal = -normal }
        let up = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(up, normal))
        let offPos = pos + normal * 0.025
        return simd_float4x4(SIMD4(right,0), SIMD4(up,0), SIMD4(normal,0), SIMD4(offPos,1))
    }

    @objc private func handleResize(_ g: UIPanGestureRecognizer) {
        guard let idStr = g.name, let id = UUID(uuidString: idStr), let n = nodes[id] else { return }
        if g.state == .began { resizeNodeID = id; resizeStartWidth = n.physicalWidth }
        if g.state == .changed {
            let dx = Float(g.translation(in: leftStage).x)
            n.physicalWidth = max(0.75, min(2.4, resizeStartWidth + dx * 0.004))
            n.physicalHeight = n.physicalWidth * (9.0 / 16.0)
        }
        if g.state == .ended || g.state == .cancelled { resizeNodeID = nil }
    }

    @objc private func tick() {
        let w = leftStage.bounds.width, h = leftStage.bounds.height
        guard w > 10, h > 10 else { return }

        if lastMode == .ar {
            guard arView.session.currentFrame != nil else { return }
            for n in nodes.values {
                if n.anchor == nil && dragNodeID != n.id { placeNodeInFrontOfCamera(n) }
                let hw = n.physicalWidth * 0.5, hh = n.physicalHeight * 0.5
                let extraB = n.physicalHeight * Float(n.barSpaceBelow / n.screenHeight)
                let locals = [SIMD4<Float>(-hw, hh, 0, 1), SIMD4<Float>(hw, hh, 0, 1),
                              SIMD4<Float>(hw, -hh - extraB, 0, 1), SIMD4<Float>(-hw, -hh - extraB, 0, 1)]
                var dst: [CGPoint] = []
                var valid = true
                for lv in locals {
                    let wp4 = simd_mul(n.worldTransform, lv)
                    guard let p = arView.project(SIMD3(wp4.x, wp4.y, wp4.z)), p.x.isFinite, p.y.isFinite else { valid = false; break }
                    dst.append(p)
                }
                if valid, let mat = computeHomography(from: [
                    CGPoint(x:0,y:0), CGPoint(x:n.baseWidth,y:0),
                    CGPoint(x:n.baseWidth,y:n.baseHeight), CGPoint(x:0,y:n.baseHeight)], to: dst) {
                    n.rootView.isHidden = false
                    n.rootView.layer.transform = mat
                } else { n.rootView.isHidden = true }
            }
        } else {
            headTracker.update()
            cinemaCameraNode.eulerAngles = SCNVector3(headTracker.pitchOffset, -headTracker.yawOffset, 0)
            for n in nodes.values {
                let dx = CGFloat((n.virtualYawOffset - headTracker.yawOffset) * 520.0)
                let dy = CGFloat((headTracker.pitchOffset - n.virtualPitchOffset) * 420.0)
                let baseS = CGFloat(n.physicalWidth / 1.15) * (isVRMode ? 0.42 : 0.72) * CGFloat(vrZoom)
                let s = max(0.28, min(1.3, baseS * (w / 900.0)))
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, (w - n.baseWidth * s)*0.5 + dx, (h - n.baseHeight * s)*0.48 + dy, 0)
                t = CATransform3DScale(t, s, s, 1)
                n.rootView.isHidden = false
                n.rootView.layer.transform = t
            }
        }

        if isVRMode {
            let r = UIGraphicsImageRenderer(size: leftStage.bounds.size)
            rightMirrorView.image = r.image { _ in leftStage.drawHierarchy(in: leftStage.bounds, afterScreenUpdates: false) }
            rightMirrorView.transform = CGAffineTransform(translationX: CGFloat(vrIPD * 18.0), y: 0)
        }
    }
}

struct SpatialARView: UIViewRepresentable {
    @ObservedObject var state: AppState
    func makeUIView(context: Context) -> SpatialAREngineView { SpatialAREngineView(frame: .zero) }
    func updateUIView(_ uiView: SpatialAREngineView, context: Context) { uiView.apply(state: state) }
}