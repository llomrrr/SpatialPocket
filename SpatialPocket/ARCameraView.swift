import SwiftUI
import UIKit
import ARKit
import RealityKit
import CoreMotion
import WebKit
import AVFoundation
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
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        refLook = nil; yawOffset = 0; pitchOffset = 0
    }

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

// Pure OLED black void with ONLY a soft diffused white floor glow pool (zero grid/lines)
final class SoftWhiteFloorGlowView: UIView {
    private let glowLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false

        glowLayer.type = .radial
        glowLayer.colors = [
            UIColor(white: 1.0, alpha: 0.22).cgColor,
            UIColor(white: 1.0, alpha: 0.08).cgColor,
            UIColor(white: 1.0, alpha: 0.02).cgColor,
            UIColor.clear.cgColor
        ]
        glowLayer.locations = [0.0, 0.35, 0.68, 1.0]
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(glowLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateOffset(yaw: Float, pitch: Float) {
        let w = bounds.width, h = bounds.height
        guard w > 10, h > 10 else { return }
        let gw = w * 0.78, gh = h * 0.34
        let cx = w * 0.5 - CGFloat(yaw * 140.0)
        let cy = h * 0.80 + CGFloat(pitch * 180.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.frame = CGRect(x: cx - gw * 0.5, y: cy - gh * 0.5, width: gw, height: gh)
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateOffset(yaw: 0, pitch: 0)
    }
}

final class CornerArcResizeHandle: UIView {
    private let arc = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .clear
        arc.fillColor = UIColor.clear.cgColor
        arc.strokeColor = UIColor(white: 1, alpha: 0.72).cgColor
        arc.lineWidth = 4.0; arc.lineCap = .round
        layer.addSublayer(arc)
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
        bar.backgroundColor = UIColor(white: 1, alpha: 0.86)
        bar.layer.cornerRadius = 2.5
        bar.isUserInteractionEnabled = false
        addSubview(bar)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hov(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: (bounds.width - 118)*0.5, y: (bounds.height - 5)*0.5, width: 118, height: 5)
    }
    func setState(highlighted: Bool, wallSnapped: Bool) {
        bar.backgroundColor = wallSnapped ? .systemCyan : (highlighted ? .white : UIColor(white: 1, alpha: 0.86))
    }
    @objc private func hov(_ g: UIHoverGestureRecognizer) {
        setState(highlighted: g.state == .began || g.state == .changed, wallSnapped: false)
    }
}

final class SpatialVideoPlayerView: UIView {
    private var player: AVPlayer?
    private let playerLayer = AVPlayerLayer()
    private let playBtn = UIButton(type: .system)
    private let slider = UISlider()
    private var timeObserver: Any?
    private var isScrubbing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)

        playBtn.setImage(UIImage(systemName: "pause.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
        playBtn.tintColor = .white
        playBtn.backgroundColor = UIColor(white: 0.12, alpha: 0.72)
        playBtn.layer.cornerRadius = 20
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        addSubview(playBtn)

        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.3)
        slider.addTarget(self, action: #selector(scrubBegan), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(slider)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
        playBtn.frame = CGRect(x: 24, y: bounds.height - 60, width: 40, height: 40)
        slider.frame = CGRect(x: 78, y: bounds.height - 54, width: bounds.width - 140, height: 28)
    }

    func load(url: URL) {
        stop()
        let p = AVPlayer(url: url)
        player = p; playerLayer.player = p; p.play(); updateIcon(playing: true)
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self = self, !self.isScrubbing, let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 else { return }
            self.slider.value = Float(t.seconds / dur)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(didEnd), name: .AVPlayerItemDidPlayToEndTime, object: p.currentItem)
    }

    func stop() {
        if let obs = timeObserver, let p = player { p.removeTimeObserver(obs) }
        timeObserver = nil
        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
        player?.pause(); player = nil; playerLayer.player = nil
    }

    @objc private func didEnd() { player?.seek(to: .zero); player?.play() }
    @objc private func togglePlay() {
        guard let p = player else { return }
        if p.timeControlStatus == .playing { p.pause(); updateIcon(playing: false) }
        else { p.play(); updateIcon(playing: true) }
    }
    private func updateIcon(playing: Bool) {
        playBtn.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
    }
    @objc private func scrubBegan() { isScrubbing = true }
    @objc private func scrubChanged() {
        guard let p = player, let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 else { return }
        p.seek(to: CMTime(seconds: Double(slider.value) * dur, preferredTimescale: 600))
    }
    @objc private func scrubEnded() { isScrubbing = false }
    deinit { stop() }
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
    var kind: WindowKind
    let baseWidth: CGFloat = 960
    let screenHeight: CGFloat = 540
    let barSpaceBelow: CGFloat = 46
    var baseHeight: CGFloat { screenHeight + barSpaceBelow }

    var physicalWidth: Float = 1.05
    var physicalHeight: Float = 0.59
    var preFullscreenWidth: Float = 1.05
    var isVideoFullscreen: Bool = false
    var worldTransform: simd_float4x4 = matrix_identity_float4x4
    var anchor: ARAnchor?
    var lastCorners: [CGPoint] = []
    var lastLoadedToken: Int = 0
    var isWallSnapped: Bool = false
    var virtualYawOffset: Float = 0
    var virtualPitchOffset: Float = 0

    let rootView = UIView()
    let container = UIView()
    let specularBorder = CAGradientLayer()
    let specularMask = CAShapeLayer()
    let webView: WKWebView
    let photoView = UIImageView()
    let videoView = SpatialVideoPlayerView()
    let dragPill = FloatingDragPill()
    let closeButton = UIButton(type: .system)
    let resizeHandle = CornerArcResizeHandle()

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onMetaUpdate: ((UUID, Bool, Bool, Bool, String?) -> Void)?

    private static let inlineFullscreenShim = """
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
      function forceInline(v){
        if (!v || !v.setAttribute) return;
        v.setAttribute('playsinline', ''); v.setAttribute('webkit-playsinline', '');
        v.playsInline = true;
        v.webkitEnterFullscreen = function(){ setFS(true); };
        v.webkitEnterFullScreen = function(){ setFS(true); };
      }
      function scanVideos(){ document.querySelectorAll('video').forEach(forceInline); }
      function post(m){ try{ window.webkit.messageHandlers.spatialFullscreen.postMessage(m); }catch(e){} }
      function setFS(on){
        injectCSS(); scanVideos();
        document.documentElement.classList.toggle('sp-fs', on);
        window.dispatchEvent(new Event('resize'));
        post(on ? 'enter' : 'exit');
      }
      function toggleFS(){ setFS(!document.documentElement.classList.contains('sp-fs')); }

      injectCSS(); scanVideos();
      document.addEventListener('DOMContentLoaded', () => { injectCSS(); scanVideos(); });
      new MutationObserver(scanVideos).observe(document.documentElement, { childList: true, subtree: true });

      Object.defineProperty(document,'fullscreenEnabled',{get:()=>true, configurable:true});
      Object.defineProperty(document,'webkitFullscreenEnabled',{get:()=>true, configurable:true});
      Object.defineProperty(document,'fullscreenElement',{get:()=>document.documentElement.classList.contains('sp-fs')?document.documentElement:null, configurable:true});
      Element.prototype.requestFullscreen = function(){ setFS(true); return Promise.resolve(); };
      Element.prototype.webkitRequestFullscreen = function(){ setFS(true); };
      if (typeof HTMLVideoElement !== 'undefined') {
        HTMLVideoElement.prototype.webkitEnterFullscreen = function(){ setFS(true); };
        HTMLVideoElement.prototype.webkitEnterFullScreen = function(){ setFS(true); };
      }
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
        self.kind = item.kind
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = false
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.inlineFullscreenShim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 540), configuration: cfg)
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
        rootView.layer.anchorPoint = .zero
        rootView.layer.position = .zero
        rootView.backgroundColor = .clear
        rootView.clipsToBounds = false
        rootView.isHidden = true
        rootView.layer.contentsScale = sc
        // Single rigid shadow directly on rootView (zero sublayer lag/desync)
        rootView.layer.shadowPath = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight), cornerRadius: 30).cgPath

        container.frame = CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight)
        container.layer.cornerRadius = 30
        container.clipsToBounds = true
        container.backgroundColor = .black
        container.layer.contentsScale = sc

        specularBorder.frame = container.bounds
        specularBorder.colors = [
            UIColor(white: 1, alpha: 0.44).cgColor,
            UIColor(white: 1, alpha: 0.14).cgColor,
            UIColor(white: 1, alpha: 0.06).cgColor
        ]
        specularBorder.startPoint = CGPoint(x: 0.5, y: 0)
        specularBorder.endPoint = CGPoint(x: 0.5, y: 1)
        specularMask.path = UIBezierPath(roundedRect: container.bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 29.25).cgPath
        specularMask.fillColor = UIColor.clear.cgColor
        specularMask.strokeColor = UIColor.white.cgColor
        specularMask.lineWidth = 1.5
        specularBorder.mask = specularMask

        webView.frame = container.bounds
        photoView.frame = container.bounds
        photoView.contentMode = .scaleAspectFit
        photoView.backgroundColor = .black
        photoView.isHidden = true
        videoView.frame = container.bounds
        videoView.isHidden = true

        container.addSubview(webView)
        container.addSubview(photoView)
        container.addSubview(videoView)
        resizeHandle.frame = CGRect(x: baseWidth - 78, y: screenHeight - 78, width: 78, height: 78)
        container.addSubview(resizeHandle)
        container.layer.addSublayer(specularBorder)

        dragPill.frame = CGRect(x: (baseWidth - 190)*0.5, y: screenHeight + 6, width: 190, height: 36)
        closeButton.frame = CGRect(x: dragPill.frame.minX - 52, y: screenHeight + 6, width: 36, height: 36)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor(white: 0.16, alpha: 0.72)
        closeButton.layer.cornerRadius = 18
        closeButton.layer.borderWidth = 0.7
        closeButton.layer.borderColor = UIColor(white: 1, alpha: 0.28).cgColor
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        rootView.addSubview(container)
        rootView.addSubview(dragPill)
        rootView.addSubview(closeButton)

        loadIfNeeded(item: item)
    }

    deinit {
        videoView.stop()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "spatialFullscreen")
    }

    func updateStyle(mode: EnvironmentMode, isActive: Bool, wallSnapped: Bool) {
        specularBorder.opacity = isActive ? 1.0 : 0.45
        container.alpha = isActive ? 1.0 : 0.88
        if mode == .black {
            rootView.layer.shadowColor = UIColor.white.cgColor
            rootView.layer.shadowOpacity = isActive ? 0.30 : 0.14
            rootView.layer.shadowRadius = 42
            rootView.layer.shadowOffset = .zero
        } else {
            rootView.layer.shadowColor = UIColor.black.cgColor
            rootView.layer.shadowOpacity = wallSnapped ? 0.62 : 0.50
            rootView.layer.shadowRadius = wallSnapped ? 16 : 26
            rootView.layer.shadowOffset = CGSize(width: 0, height: wallSnapped ? 6 : 12)
        }
    }

    func loadIfNeeded(item: SpatialWindowItem) {
        guard lastLoadedToken != item.navigationToken, let url = URL(string: item.urlString) else { return }
        lastLoadedToken = item.navigationToken
        kind = item.kind
        switch item.kind {
        case .photo:
            videoView.stop(); videoView.isHidden = true; webView.isHidden = true; photoView.isHidden = false
            if let data = try? Data(contentsOf: url) { photoView.image = UIImage(data: data) }
        case .video:
            photoView.isHidden = true; webView.isHidden = true; videoView.isHidden = false
            videoView.load(url: url)
        default:
            videoView.stop(); videoView.isHidden = true; photoView.isHidden = true; webView.isHidden = false
            webView.load(URLRequest(url: url))
        }
    }

    @objc private func handleClose() { onClose?(id) }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "spatialFullscreen", let action = message.body as? String else { return }
        if action == "enter" && !isVideoFullscreen {
            isVideoFullscreen = true; preFullscreenWidth = physicalWidth
            physicalWidth = min(2.4, physicalWidth * 1.50)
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
    private let blackGlowFloor = SoftWhiteFloorGlowView()
    private let leftStage = UIView()
    private let rightMirrorView = UIImageView()
    private let leftVignette = CAShapeLayer()
    private let rightVignette = CAShapeLayer()
    private let headTracker = HeadRotationTracker()
    private var displayLink: CADisplayLink?
    private var nodes: [UUID: SpatialWindowNode] = [:]
    private var activeNodeID: UUID?
    private var lastMode: EnvironmentMode = .ar
    private var lastRecenter = 0, lastVRRecenter = 0, lastBack = 0, lastForward = 0, lastReload = 0
    private var arRunning = false
    private var dragNodeID: UUID?
    private var resizeNodeID: UUID?
    private var resizeStartWidth: Float = 1.05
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
        arView.session.delegate = self
        leftStage.addSubview(arView)

        blackGlowFloor.isHidden = true
        leftStage.addSubview(blackGlowFloor)

        rightMirrorView.backgroundColor = .black
        rightMirrorView.contentMode = .scaleToFill
        rightMirrorView.isHidden = true
        rightMirrorView.isUserInteractionEnabled = false
        addSubview(rightMirrorView)

        [leftVignette, rightVignette].forEach {
            $0.fillRule = .evenOdd; $0.fillColor = UIColor.black.cgColor; $0.isHidden = true
            layer.addSublayer($0)
        }

        let dl = CADisplayLink(target: self, selector: #selector(tick))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { displayLink?.invalidate(); arView.session.pause(); headTracker.stop() }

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
        blackGlowFloor.frame = leftStage.bounds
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

        if lastMode != state.environmentMode || (!arRunning && state.environmentMode == .ar) {
            lastMode = state.environmentMode
            switchMode(state.environmentMode)
        }

        let validIDs = Set(state.windows.map { $0.id })
        for (id, node) in nodes where !validIDs.contains(id) {
            if let a = node.anchor { arView.session.remove(anchor: a) }
            node.videoView.stop()
            node.rootView.removeFromSuperview(); nodes.removeValue(forKey: id)
        }
        for (idx, item) in state.windows.enumerated() {
            if let existing = nodes[item.id] {
                existing.loadIfNeeded(item: item)
                existing.updateStyle(mode: state.environmentMode, isActive: item.id == activeNodeID, wallSnapped: existing.isWallSnapped)
            } else {
                let n = SpatialWindowNode(item: item)
                n.virtualYawOffset = Float(idx) * 0.55 - (idx == 0 ? 0 : 0.25)
                n.onSelect = { [weak self] id in Task { @MainActor in self?.stateRef?.selectWindow(id: id) } }
                n.onClose = { [weak self] id in Task { @MainActor in self?.stateRef?.closeWindow(id: id) } }
                n.onMetaUpdate = { [weak self] id, l, b, f, t in Task { @MainActor in self?.stateRef?.updateWindowMeta(id: id, isLoading: l, canGoBack: b, canGoForward: f, title: t) } }
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
                pan.allowedScrollTypesMask = .continuous; pan.name = item.id.uuidString
                n.dragPill.addGestureRecognizer(pan)
                let rpan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
                rpan.allowedScrollTypesMask = .continuous; rpan.name = item.id.uuidString
                n.resizeHandle.addGestureRecognizer(rpan)
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelect(_:)))
                tap.name = item.id.uuidString; tap.cancelsTouchesInView = false
                n.rootView.addGestureRecognizer(tap)
                n.updateStyle(mode: state.environmentMode, isActive: item.id == activeNodeID, wallSnapped: false)
                leftStage.addSubview(n.rootView)
                nodes[item.id] = n
                if state.environmentMode == .ar { placeNodeInFrontOfCamera(n) }
            }
        }

        if lastRecenter != state.recenterTrigger { lastRecenter = state.recenterTrigger; recenterAll() }
        if lastVRRecenter != state.vrRecenterTrigger { lastVRRecenter = state.vrRecenterTrigger; headTracker.recenter(); recenterAll() }
        if let aid = activeNodeID, let n = nodes[aid], n.kind != .photo && n.kind != .video {
            if lastBack != state.backTrigger { lastBack = state.backTrigger; n.webView.goBack() }
            if lastForward != state.forwardTrigger { lastForward = state.forwardTrigger; n.webView.goForward() }
            if lastReload != state.reloadTrigger { lastReload = state.reloadTrigger; n.webView.reload() }
        }
    }

    private func switchMode(_ mode: EnvironmentMode) {
        if mode == .ar {
            arView.isHidden = false; blackGlowFloor.isHidden = true; headTracker.stop()
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = [.horizontal, .vertical]
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { cfg.sceneReconstruction = .mesh }
            arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
            arRunning = true
            nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
        } else {
            arView.session.pause(); arRunning = false
            arView.isHidden = true; blackGlowFloor.isHidden = false
            nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
            headTracker.start()
        }
    }

    private func placeNodeInFrontOfCamera(_ n: SpatialWindowNode) {
        guard let f = arView.session.currentFrame else { return }
        var t = matrix_identity_float4x4; t.columns.3.z = -2.05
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
                n.isWallSnapped = false; placeNodeInFrontOfCamera(n)
            }
        }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for a in anchors {
            if let n = nodes.values.first(where: { $0.anchor?.identifier == a.identifier }), dragNodeID != n.id {
                n.worldTransform = a.transform
            }
        }
    }

    @objc private func handleSelect(_ g: UITapGestureRecognizer) {
        guard let s = g.name, let id = UUID(uuidString: s) else { return }
        Task { @MainActor in self.stateRef?.selectWindow(id: id) }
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
                    let cam = SIMD3(f.camera.transform.columns.3.x, f.camera.transform.columns.3.y, f.camera.transform.columns.3.z)
                    n.worldTransform = wallMountedTransform(hit.worldTransform, camPos: cam)
                    n.isWallSnapped = true; n.dragPill.setState(highlighted: true, wallSnapped: true)
                } else if let ray = arView.ray(through: pt) {
                    let pos = ray.origin + simd_normalize(ray.direction) * 1.95
                    let cam = SIMD3(f.camera.transform.columns.3.x, f.camera.transform.columns.3.y, f.camera.transform.columns.3.z)
                    let look = simd_normalize(cam - pos)
                    let right = simd_normalize(simd_cross(SIMD3(0,1,0), look))
                    let up = simd_cross(look, right)
                    n.worldTransform = simd_float4x4(SIMD4(right,0), SIMD4(up,0), SIMD4(look,0), SIMD4(pos,1))
                    n.isWallSnapped = false; n.dragPill.setState(highlighted: true, wallSnapped: false)
                }
            }
            if g.state == .ended || g.state == .cancelled {
                dragNodeID = nil; n.dragPill.setState(highlighted: false, wallSnapped: n.isWallSnapped)
                if let old = n.anchor { arView.session.remove(anchor: old) }
                let a = ARAnchor(transform: n.worldTransform); n.anchor = a; arView.session.add(anchor: a)
                n.updateStyle(mode: lastMode, isActive: id == activeNodeID, wallSnapped: n.isWallSnapped)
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
        return simd_float4x4(SIMD4(right,0), SIMD4(up,0), SIMD4(normal,0), SIMD4(pos + normal * 0.025, 1))
    }

    @objc private func handleResize(_ g: UIPanGestureRecognizer) {
        guard let idStr = g.name, let id = UUID(uuidString: idStr), let n = nodes[id] else { return }
        if g.state == .began { resizeNodeID = id; resizeStartWidth = n.physicalWidth }
        if g.state == .changed {
            n.physicalWidth = max(0.75, min(2.4, resizeStartWidth + Float(g.translation(in: leftStage).x) * 0.004))
            n.physicalHeight = n.physicalWidth * (9.0 / 16.0)
        }
        if g.state == .ended || g.state == .cancelled { resizeNodeID = nil }
    }

    @objc private func tick() {
        let w = leftStage.bounds.width, h = leftStage.bounds.height
        guard w > 10, h > 10 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if lastMode == .ar {
            guard let frame = arView.session.currentFrame else { return }
            let invCam = simd_inverse(frame.camera.transform)

            for n in nodes.values {
                if n.anchor == nil && dragNodeID != n.id { placeNodeInFrontOfCamera(n) }
                let hw = n.physicalWidth * 0.5, hh = n.physicalHeight * 0.5
                let extraB = n.physicalHeight * Float(n.barSpaceBelow / n.screenHeight)
                let locals = [SIMD4<Float>(-hw, hh, 0, 1), SIMD4<Float>(hw, hh, 0, 1),
                              SIMD4<Float>(hw, -hh - extraB, 0, 1), SIMD4<Float>(-hw, -hh - extraB, 0, 1)]
                var raw: [CGPoint] = []; var valid = true
                for lv in locals {
                    let wp = simd_mul(n.worldTransform, lv)
                    let camPt = simd_mul(invCam, wp)
                    guard camPt.z < -0.15 else { valid = false; break }
                    guard let p = arView.project(SIMD3(wp.x, wp.y, wp.z)),
                          p.x.isFinite, p.y.isFinite,
                          abs(p.x) < w * 4.0, abs(p.y) < h * 4.0 else { valid = false; break }
                    raw.append(p)
                }
                guard valid else { n.rootView.isHidden = true; n.lastCorners.removeAll(); continue }

                let dst: [CGPoint]
                if n.lastCorners.count == 4 && dragNodeID != n.id && resizeNodeID != n.id {
                    var maxD: CGFloat = 0
                    for i in 0..<4 { maxD = max(maxD, hypot(raw[i].x - n.lastCorners[i].x, raw[i].y - n.lastCorners[i].y)) }
                    if maxD < 0.75 { dst = n.lastCorners }
                    else if maxD < 2.2 { dst = zip(n.lastCorners, raw).map { CGPoint(x: ($0.x + $1.x)*0.5, y: ($0.y + $1.y)*0.5) } }
                    else { dst = raw }
                } else { dst = raw }
                n.lastCorners = dst

                if let mat = computeHomography(from: [
                    CGPoint(x:0,y:0), CGPoint(x:n.baseWidth,y:0),
                    CGPoint(x:n.baseWidth,y:n.baseHeight), CGPoint(x:0,y:n.baseHeight)], to: dst) {
                    n.rootView.isHidden = false
                    n.rootView.layer.transform = mat
                } else { n.rootView.isHidden = true }
            }
        } else {
            headTracker.update()
            blackGlowFloor.updateOffset(yaw: headTracker.yawOffset, pitch: headTracker.pitchOffset)
            for n in nodes.values {
                let dx = CGFloat((n.virtualYawOffset - headTracker.yawOffset) * 520.0)
                let dy = CGFloat((headTracker.pitchOffset - n.virtualPitchOffset) * 420.0)
                let baseS = CGFloat(n.physicalWidth / 1.05) * (isVRMode ? 0.42 : 0.70) * CGFloat(vrZoom)
                let s = max(0.28, min(1.3, baseS * (w / 900.0)))
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, (w - n.baseWidth * s)*0.5 + dx, (h - n.baseHeight * s)*0.44 + dy, 0)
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