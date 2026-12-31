import SwiftUI
import UIKit
import ARKit
import RealityKit
import CoreMotion
import CoreImage
import WebKit
import AVFoundation
import Photos
import GameController
import QuartzCore

enum URLPolicy {
    static let blocked: Set<String> = ["youtube", "vnd.youtube", "nflx", "instagram", "itms-apps", "itms-appss", "tel", "mailto", "sms"]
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

final class SoftWhiteFloorGlowView: UIView {
    private let glowLayer = CAGradientLayer()
    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .black; isUserInteractionEnabled = false
        glowLayer.type = .radial
        glowLayer.colors = [UIColor(white: 1, alpha: 0.22).cgColor, UIColor(white: 1, alpha: 0.08).cgColor,
                            UIColor(white: 1, alpha: 0.02).cgColor, UIColor.clear.cgColor]
        glowLayer.locations = [0.0, 0.35, 0.68, 1.0]
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5); glowLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glowLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    func updateOffset(yaw: Float, pitch: Float) {
        let w = bounds.width, h = bounds.height
        guard w > 10, h > 10 else { return }
        let gw = w * 0.78, gh = h * 0.34
        let cx = w * 0.5 - CGFloat(yaw * 140.0)
        let cy = h * 0.80 + CGFloat(pitch * 180.0)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glowLayer.frame = CGRect(x: cx - gw * 0.5, y: cy - gh * 0.5, width: gw, height: gh)
        CATransaction.commit()
    }
    override func layoutSubviews() { super.layoutSubviews(); updateOffset(yaw: 0, pitch: 0) }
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
        bar.backgroundColor = UIColor(white: 1, alpha: 0.86); bar.layer.cornerRadius = 2.5
        bar.isUserInteractionEnabled = false; addSubview(bar)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hov(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let bw = min(118, bounds.width - 16)
        bar.frame = CGRect(x: (bounds.width - bw)*0.5, y: (bounds.height - 5)*0.5, width: bw, height: 5)
    }
    func setState(highlighted: Bool, wallSnapped: Bool) {
        bar.backgroundColor = wallSnapped ? .systemCyan : (highlighted ? .white : UIColor(white: 1, alpha: 0.86))
    }
    @objc private func hov(_ g: UIHoverGestureRecognizer) {
        setState(highlighted: g.state == .began || g.state == .changed, wallSnapped: false)
    }
}

final class SpatialVideoPlayerView: UIView {
    var sharedPlayer: AVPlayer? { didSet { playerLayer.player = sharedPlayer } }
    private let playerLayer = AVPlayerLayer()
    private let playBtn = UIButton(type: .system)
    private let slider = UISlider()
    private var timeObserver: Any?
    private var isScrubbing = false
    private var ownsPlayer = false

    override init(frame: CGRect) {
        super.init(frame: frame); backgroundColor = .black
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
        playBtn.setImage(UIImage(systemName: "pause.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
        playBtn.tintColor = .white; playBtn.backgroundColor = UIColor(white: 0.12, alpha: 0.72)
        playBtn.layer.cornerRadius = 20
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        addSubview(playBtn)
        slider.minimumTrackTintColor = .white; slider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.3)
        slider.addTarget(self, action: #selector(scrubBegan), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(slider)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
        playBtn.frame = CGRect(x: 20, y: bounds.height - 56, width: 40, height: 40)
        slider.frame = CGRect(x: 72, y: bounds.height - 50, width: max(60, bounds.width - 130), height: 28)
    }
    func load(item: AVPlayerItem) {
        stop()
        let p = AVPlayer(playerItem: item)
        sharedPlayer = p; ownsPlayer = true; p.play(); updateIcon(playing: true)
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self = self, !self.isScrubbing, let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 else { return }
            self.slider.value = Float(t.seconds / dur)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(didEnd), name: .AVPlayerItemDidPlayToEndTime, object: item)
    }
    func stop() {
        if ownsPlayer {
            if let obs = timeObserver, let p = sharedPlayer { p.removeTimeObserver(obs) }
            timeObserver = nil
            NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
            sharedPlayer?.pause()
        }
        sharedPlayer = nil; ownsPlayer = false
    }
    @objc private func didEnd() { sharedPlayer?.seek(to: .zero); sharedPlayer?.play() }
    @objc private func togglePlay() {
        guard let p = sharedPlayer else { return }
        if p.timeControlStatus == .playing { p.pause(); updateIcon(playing: false) }
        else { p.play(); updateIcon(playing: true) }
    }
    private func updateIcon(playing: Bool) {
        playBtn.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
    }
    @objc private func scrubBegan() { isScrubbing = true }
    @objc private func scrubChanged() {
        guard let p = sharedPlayer, let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 else { return }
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

struct PrimarySettingsPanel: View {
    @ObservedObject var state: AppState
    let onOpenURLKeyboard: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("SpatialPocket").font(.system(size: 22, weight: .bold)).foregroundColor(.white)
                Spacer()
                if state.ps4Connected {
                    Label("PS4", systemImage: "gamecontroller.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.cyan)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.cyan.opacity(0.18), in: Capsule())
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { state.showPrimarySettings = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold)).foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.16), in: Circle())
                }
            }

            HStack(spacing: 12) {
                appTile("YouTube", "play.rectangle.fill", .red) { state.openYouTube() }
                appTile("Netflix", "film.fill", .red.opacity(0.8)) { state.openNetflix() }
                appTile("Instagram", "camera.fill", .pink) { state.openInstagram() }
                appTile("Gallery", "photo.on.rectangle.angled", .cyan) { state.openGallery() }
            }

            HStack(spacing: 10) {
                Button(action: onOpenURLKeyboard) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                        Text("Search or enter URL...").lineLimit(1)
                        Spacer()
                        Image(systemName: "keyboard")
                    }
                    .font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }
                Button {
                    state.isVRMode.toggle()
                    if state.isVRMode { withAnimation(.easeInOut(duration: 0.25)) { state.showPrimarySettings = false } }
                } label: {
                    Label(state.isVRMode ? "Exit VR" : "VR", systemImage: state.isVRMode ? "xmark.circle.fill" : "eyeglasses")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(state.isVRMode ? .white : .black)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(state.isVRMode ? Color.red.opacity(0.75) : Color.white, in: Capsule())
                }
                Button { state.recenterTrigger &+= 1 } label: {
                    Image(systemName: "scope").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
            }

            VStack(spacing: 12) {
                Picker("Mode", selection: $state.environmentMode) {
                    ForEach(EnvironmentMode.allCases) { m in Text(m.rawValue).tag(m) }
                }.pickerStyle(.segmented)
                HStack(spacing: 12) {
                    Label("Camera", systemImage: "camera.aperture").font(.system(size: 13, weight: .medium)).frame(width: 92, alignment: .leading)
                    Slider(value: $state.cameraDim, in: 0.0...0.95)
                }
                HStack(spacing: 12) {
                    Label("Screen", systemImage: "sun.max.fill").font(.system(size: 13, weight: .medium)).frame(width: 92, alignment: .leading)
                    Slider(value: $state.brightness, in: 0.05...1.0)
                }
                if state.isVRMode {
                    HStack(spacing: 10) {
                        Text("IPD").font(.system(size: 12, weight: .semibold)).frame(width: 34, alignment: .leading)
                        Slider(value: $state.vrIPD, in: -1...1)
                        Text("Size").font(.system(size: 12, weight: .semibold)).frame(width: 32)
                        Slider(value: $state.vrZoom, in: 0.65...1.45)
                        Text("Curve").font(.system(size: 12, weight: .semibold)).frame(width: 40)
                        Slider(value: $state.vrLensCurve, in: 0...1)
                    }
                }
            }.foregroundColor(.white)

            HStack(spacing: 28) {
                Button { state.backTrigger &+= 1 } label: { Label("Back", systemImage: "chevron.left") }
                Button { state.reloadTrigger &+= 1 } label: { Label("Reload", systemImage: "arrow.clockwise") }
                Button { state.forwardTrigger &+= 1 } label: { Label("Forward", systemImage: "chevron.right") }
            }
            .font(.system(size: 14, weight: .semibold)).foregroundColor(.white.opacity(0.9))
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.84))
    }

    private func appTile(_ title: String, _ icon: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 26, weight: .semibold)).foregroundColor(tint)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
            }
            .frame(maxWidth: .infinity).frame(height: 88)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
        }
        .hoverEffect(.highlight)
    }
}

final class SpatialWindowNode: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let id: UUID
    let isPrimary: Bool
    var kind: WindowKind
    var baseWidth: CGFloat
    var screenHeight: CGFloat
    let barSpaceBelow: CGFloat = 46
    let keyboardExtraHeight: CGFloat = 250
    var baseHeight: CGFloat { screenHeight + barSpaceBelow }

    var physicalWidth: Float
    var physicalHeight: Float
    var preFullscreenWidth: Float
    var isVideoFullscreen: Bool = false
    var worldTransform: simd_float4x4 = matrix_identity_float4x4
    var anchor: ARAnchor?
    var lastCorners: [CGPoint] = []
    var lastLoadedToken: Int = 0
    var isWallSnapped: Bool = false
    var virtualYawOffset: Float = 0
    var virtualPitchOffset: Float = 0
    var settingsVisible = false
    var keyboardVisible = false

    let rootView = UIView()
    let container = UIView()
    let specularBorder = CAGradientLayer()
    let specularMask = CAShapeLayer()
    let webView: WKWebView
    let photoView = UIImageView()
    let videoView = SpatialVideoPlayerView()
    let cursorDot = UIView()
    var cursorNorm: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var galleryHost: UIHostingController<SpatialGalleryView>?
    var settingsHost: UIHostingController<PrimarySettingsPanel>?
    var keyboardHost: UIHostingController<GlassKeyboardView>?

    let dragPill = FloatingDragPill()
    let closeButton = UIButton(type: .system)
    let gearButton = UIButton(type: .system)
    let resizeHandle = CornerArcResizeHandle()

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onToggleSettings: (() -> Void)?
    var onOpenWebKeyboard: ((UUID, String) -> Void)?
    var onMetaUpdate: ((UUID, Bool, Bool, Bool, String?) -> Void)?

    // Blocks native iOS keyboard + blocks native iOS fullscreen hijack!
    private static let spatialWebShim = """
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
      function isTextInput(el){
        if (!el) return false;
        const tag = (el.tagName || '').toLowerCase();
        if (tag === 'textarea') return true;
        if (el.isContentEditable) return true;
        if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          return ['text','search','url','email','password','tel','number'].includes(t);
        }
        return false;
      }
      function interceptInput(el){
        if (!isTextInput(el)) return;
        el.setAttribute('inputmode', 'none'); // prevents iOS native keyboard from appearing!
        window.__spActiveInput = el;
        try { window.webkit.messageHandlers.spatialKeyboard.postMessage({action:'open', text: el.value || ''}); } catch(e){}
      }
      function scanAll(){
        document.querySelectorAll('video').forEach(forceInline);
        document.querySelectorAll('input, textarea, [contenteditable="true"]').forEach(el => {
          if (isTextInput(el) && el.getAttribute('inputmode') !== 'none') el.setAttribute('inputmode', 'none');
        });
      }
      function postFS(m){ try{ window.webkit.messageHandlers.spatialFullscreen.postMessage(m); }catch(e){} }
      function setFS(on){
        injectCSS(); scanAll();
        document.documentElement.classList.toggle('sp-fs', on);
        window.dispatchEvent(new Event('resize'));
        postFS(on ? 'enter' : 'exit');
      }
      function toggleFS(){ setFS(!document.documentElement.classList.contains('sp-fs')); }

      injectCSS(); scanAll();
      document.addEventListener('DOMContentLoaded', () => { injectCSS(); scanAll(); });
      new MutationObserver(scanAll).observe(document.documentElement, { childList: true, subtree: true });

      document.addEventListener('focusin', function(e){
        if (isTextInput(e.target)) { interceptInput(e.target); e.target.blur(); }
      }, true);
      document.addEventListener('click', function(e){
        const btn = e.target && e.target.closest && e.target.closest('.ytp-fullscreen-button, [aria-label*="Full screen" i], [title*="Full screen" i], [aria-label*="Exit full screen" i]');
        if (btn) { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); toggleFS(); return; }
        if (isTextInput(e.target)) { e.preventDefault(); interceptInput(e.target); e.target.blur(); }
      }, true);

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
    })();
    """

    init(item: SpatialWindowItem, state: AppState) {
        self.id = item.id; self.isPrimary = item.isPrimary; self.kind = item.kind
        let isPortrait = (item.kind == .instagram)
        self.baseWidth = isPortrait ? 500 : 960
        self.screenHeight = isPortrait ? 888 : 540
        self.physicalWidth = isPortrait ? 0.56 : 1.05
        self.physicalHeight = isPortrait ? 1.00 : 0.59
        self.preFullscreenWidth = self.physicalWidth

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = false
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.spatialWebShim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight), configuration: cfg)
        wv.customUserAgent = isPortrait
            ? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            : "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.isOpaque = true; wv.backgroundColor = .black
        wv.layer.magnificationFilter = .trilinear
        wv.layer.minificationFilter = .trilinear
        self.webView = wv
        super.init()

        ucc.add(self, name: "spatialFullscreen")
        ucc.add(self, name: "spatialKeyboard")
        wv.navigationDelegate = self; wv.uiDelegate = self

        rootView.layer.anchorPoint = .zero
        rootView.layer.position = .zero
        rootView.backgroundColor = .clear; rootView.clipsToBounds = false
        rootView.isHidden = true; rootView.layer.contentsScale = UIScreen.main.scale

        container.layer.cornerRadius = 30; container.clipsToBounds = true
        container.backgroundColor = .black; container.layer.contentsScale = UIScreen.main.scale

        specularBorder.colors = [UIColor(white: 1, alpha: 0.44).cgColor, UIColor(white: 1, alpha: 0.14).cgColor, UIColor(white: 1, alpha: 0.06).cgColor]
        specularBorder.startPoint = CGPoint(x: 0.5, y: 0); specularBorder.endPoint = CGPoint(x: 0.5, y: 1)
        specularMask.fillColor = UIColor.clear.cgColor; specularMask.strokeColor = UIColor.white.cgColor; specularMask.lineWidth = 1.5
        specularBorder.mask = specularMask

        photoView.contentMode = .scaleAspectFill; photoView.clipsToBounds = true; photoView.backgroundColor = .black; photoView.isHidden = true
        videoView.isHidden = true

        container.addSubview(webView); container.addSubview(photoView); container.addSubview(videoView)

        if item.isPrimary {
            let panel = PrimarySettingsPanel(state: state) { [weak state] in
                guard let s = state else { return }
                s.keyboardTargetsWebInput = false
                s.keyboardText = s.urlInput
                s.showGlassKeyboard = true
                withAnimation(.easeInOut(duration: 0.2)) { s.showPrimarySettings = false }
            }
            let host = UIHostingController(rootView: panel)
            host.view.backgroundColor = .clear; host.view.alpha = 0.0; host.view.isUserInteractionEnabled = false
            container.addSubview(host.view); settingsHost = host
        }

        // 3D Floating Glass Keyboard attached RIGHT UNDER the window (moves with room, NOT with face!)
        let kbBinding = Binding<String>(
            get: { [weak state] in state?.keyboardText ?? "" },
            set: { [weak state] val in state?.keyboardText = val }
        )
        let kbView = GlassKeyboardView(
            text: kbBinding,
            onType: { [weak self, weak state] ch in
                guard let s = state else { return }
                s.keyboardText.append(ch)
                if s.keyboardTargetsWebInput { self?.pushInputValueToWeb(s.keyboardText) }
            },
            onBackspace: { [weak self, weak state] in
                guard let s = state, !s.keyboardText.isEmpty else { return }
                s.keyboardText.removeLast()
                if s.keyboardTargetsWebInput { self?.pushInputValueToWeb(s.keyboardText) }
            },
            onClear: { [weak self, weak state] in
                guard let s = state else { return }
                s.keyboardText = ""
                if s.keyboardTargetsWebInput { self?.pushInputValueToWeb("") }
            },
            onGo: { [weak self, weak state] in
                guard let s = state else { return }
                if s.keyboardTargetsWebInput {
                    self?.submitWebInput()
                    s.showGlassKeyboard = false
                } else {
                    s.navigateActive(to: s.keyboardText)
                }
            },
            onClose: { [weak state] in state?.showGlassKeyboard = false }
        )
        let kbHost = UIHostingController(rootView: kbView)
        kbHost.view.backgroundColor = .clear
        kbHost.view.isHidden = true
        rootView.addSubview(kbHost.view)
        keyboardHost = kbHost

        cursorDot.frame = CGRect(x: 0, y: 0, width: 18, height: 18)
        cursorDot.backgroundColor = UIColor(white: 1, alpha: 0.92)
        cursorDot.layer.cornerRadius = 9; cursorDot.layer.borderWidth = 2; cursorDot.layer.borderColor = UIColor.systemCyan.cgColor
        cursorDot.isUserInteractionEnabled = false; cursorDot.isHidden = true
        container.addSubview(cursorDot)

        container.addSubview(resizeHandle)
        container.layer.addSublayer(specularBorder)

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), for: .normal)
        closeButton.tintColor = .white; closeButton.backgroundColor = UIColor(white: 0.16, alpha: 0.72)
        closeButton.layer.cornerRadius = 18; closeButton.layer.borderWidth = 0.7; closeButton.layer.borderColor = UIColor(white: 1, alpha: 0.28).cgColor
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        rootView.addSubview(container); rootView.addSubview(dragPill); rootView.addSubview(closeButton)
        if item.isPrimary {
            gearButton.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
            gearButton.tintColor = .white; gearButton.backgroundColor = UIColor(white: 0.16, alpha: 0.72)
            gearButton.layer.cornerRadius = 18; gearButton.layer.borderWidth = 0.7; gearButton.layer.borderColor = UIColor(white: 1, alpha: 0.28).cgColor
            gearButton.addTarget(self, action: #selector(handleGear), for: .touchUpInside)
            rootView.addSubview(gearButton)
        }

        relayoutInternal()
        loadIfNeeded(item: item, state: state)
    }

    deinit {
        videoView.stop()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "spatialFullscreen")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "spatialKeyboard")
    }

    func relayoutInternal() {
        rootView.bounds = CGRect(x: 0, y: 0, width: baseWidth, height: baseHeight)
        rootView.layer.shadowPath = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight), cornerRadius: 30).cgPath
        container.frame = CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight)
        specularBorder.frame = container.bounds
        specularMask.path = UIBezierPath(roundedRect: container.bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 29.25).cgPath
        webView.frame = container.bounds
        photoView.frame = container.bounds
        videoView.frame = container.bounds
        galleryHost?.view.frame = container.bounds
        settingsHost?.view.frame = container.bounds
        resizeHandle.frame = CGRect(x: baseWidth - 78, y: screenHeight - 78, width: 78, height: 78)

        let pillW = min(190, max(100, baseWidth * 0.34))
        dragPill.frame = CGRect(x: (baseWidth - pillW)*0.5, y: screenHeight + 6, width: pillW, height: 36)
        closeButton.frame = CGRect(x: dragPill.frame.minX - 48, y: screenHeight + 6, width: 36, height: 36)
        if isPrimary { gearButton.frame = CGRect(x: closeButton.frame.minX - 46, y: screenHeight + 6, width: 36, height: 36) }

        let kbW = max(580, min(680, baseWidth))
        keyboardHost?.view.frame = CGRect(x: (baseWidth - kbW)*0.5, y: screenHeight + 52, width: kbW, height: keyboardExtraHeight)
    }

    func applyMediaAspect(pixelW: Int, pixelH: Int) {
        guard pixelW > 0, pixelH > 0 else { return }
        let ratio = CGFloat(pixelH) / CGFloat(pixelW)
        if ratio > 1.05 {
            // Portrait (e.g., 9:16 Reels/TikTok)
            baseWidth = 540
            screenHeight = min(980, max(540, 540 * ratio))
            physicalWidth = 0.62
            physicalHeight = physicalWidth * Float(screenHeight / baseWidth)
        } else {
            // Landscape or Square
            baseWidth = 960
            screenHeight = min(960, max(360, 960 * ratio))
            physicalWidth = 1.08
            physicalHeight = physicalWidth * Float(screenHeight / baseWidth)
        }
        preFullscreenWidth = physicalWidth
        relayoutInternal()
    }

    private func pushInputValueToWeb(_ val: String) {
        let escaped = val.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        webView.evaluateJavaScript("var el=window.__spActiveInput; if(el){ var s=Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype,'value')?.set; if(s){s.call(el,\"\(escaped)\");}else{el.value=\"\(escaped)\";} el.dispatchEvent(new Event('input',{bubbles:true})); el.dispatchEvent(new Event('change',{bubbles:true})); }")
    }

    private func submitWebInput() {
        webView.evaluateJavaScript("var el=window.__spActiveInput; if(el){ if(el.form){ el.form.submit(); } else { el.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',keyCode:13,which:13,bubbles:true})); el.dispatchEvent(new KeyboardEvent('keyup',{key:'Enter',keyCode:13,which:13,bubbles:true})); } }")
    }

    func setSettingsVisible(_ visible: Bool) {
        settingsVisible = visible
        guard let v = settingsHost?.view else { return }
        // IMPORTANT: block underlying webView touches while Settings is open! (video keeps playing!)
        webView.isUserInteractionEnabled = !visible
        galleryHost?.view.isUserInteractionEnabled = !visible
        videoView.isUserInteractionEnabled = !visible
        photoView.isUserInteractionEnabled = !visible
        v.isUserInteractionEnabled = visible
        container.bringSubviewToFront(v)
        container.bringSubviewToFront(cursorDot)
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            v.alpha = visible ? 1.0 : 0.0
        }
    }

    func setKeyboardVisible(_ visible: Bool) {
        keyboardVisible = visible
        keyboardHost?.view.isHidden = !visible
        if visible { rootView.bringSubviewToFront(keyboardHost!.view) }
    }

    func updateStyle(mode: EnvironmentMode, isActive: Bool, wallSnapped: Bool) {
        specularBorder.opacity = isActive ? 1.0 : 0.45
        container.alpha = isActive ? 1.0 : 0.88
        if mode == .black {
            rootView.layer.shadowColor = UIColor.white.cgColor
            rootView.layer.shadowOpacity = isActive ? 0.30 : 0.14
            rootView.layer.shadowRadius = 42; rootView.layer.shadowOffset = .zero
        } else {
            rootView.layer.shadowColor = UIColor.black.cgColor
            rootView.layer.shadowOpacity = wallSnapped ? 0.62 : 0.50
            rootView.layer.shadowRadius = wallSnapped ? 16 : 26
            rootView.layer.shadowOffset = CGSize(width: 0, height: wallSnapped ? 6 : 12)
        }
    }

    func updateCursor(visible: Bool) {
        cursorDot.isHidden = !visible
        cursorDot.center = CGPoint(x: cursorNorm.x * baseWidth, y: cursorNorm.y * screenHeight)
    }

    func clickAtCursor() {
        let pt = CGPoint(x: cursorNorm.x * baseWidth, y: cursorNorm.y * screenHeight)
        if settingsVisible, let sv = settingsHost?.view {
            // Forward PS4 click to Settings overlay controls instead of underlying webView!
            if let hit = sv.hitTest(pt, with: nil) {
                if let btn = hit as? UIControl { btn.sendActions(for: .touchUpInside) }
                else { hit.superview.flatMap { $0 as? UIControl }?.sendActions(for: .touchUpInside) }
            }
            return
        }
        if !webView.isHidden {
            let px = Int(pt.x), py = Int(pt.y)
            webView.evaluateJavaScript("var el=document.elementFromPoint(\(px),\(py)); if(el){el.click();}")
        }
    }

    func scrollBy(dx: CGFloat, dy: CGFloat) {
        if !settingsVisible && !webView.isHidden {
            webView.evaluateJavaScript("window.scrollBy(\(Int(dx)),\(Int(dy)));")
        }
    }

    func loadIfNeeded(item: SpatialWindowItem, state: AppState) {
        guard lastLoadedToken != item.navigationToken else { return }
        lastLoadedToken = item.navigationToken; kind = item.kind
        galleryHost?.view.removeFromSuperview(); galleryHost = nil
        videoView.stop(); videoView.isHidden = true; photoView.isHidden = true; webView.isHidden = true

        switch item.kind {
        case .gallery:
            let g = SpatialGalleryView(
                onSelectPhoto: { [weak state] aid in state?.openPhotoAsset(id: aid) },
                onSelectVideo: { [weak state] aid in state?.openVideoAsset(id: aid) }
            )
            let hc = UIHostingController(rootView: g)
            hc.view.frame = container.bounds; hc.view.backgroundColor = .clear
            container.insertSubview(hc.view, belowSubview: cursorDot)
            galleryHost = hc
        case .photo:
            photoView.isHidden = false
            if let aid = item.localAssetID, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [aid], options: nil).firstObject {
                applyMediaAspect(pixelW: asset.pixelWidth, pixelH: asset.pixelHeight)
                let opts = PHImageRequestOptions(); opts.isNetworkAccessAllowed = true; opts.deliveryMode = .highQualityFormat
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1400, height: 1400), contentMode: .aspectFill, options: opts) { [weak self] img, _ in
                    self?.photoView.image = img
                }
            }
        case .video:
            videoView.isHidden = false
            if let aid = item.localAssetID, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [aid], options: nil).firstObject {
                applyMediaAspect(pixelW: asset.pixelWidth, pixelH: asset.pixelHeight)
                let opts = PHVideoRequestOptions(); opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: opts) { [weak self] pItem, _ in
                    guard let pItem = pItem else { return }
                    DispatchQueue.main.async { self?.videoView.load(item: pItem) }
                }
            }
        default:
            webView.isHidden = false
            if let url = URL(string: item.urlString) { webView.load(URLRequest(url: url)) }
        }
    }

    @objc private func handleClose() { onClose?(id) }
    @objc private func handleGear() { onToggleSettings?() }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "spatialFullscreen", let action = message.body as? String {
            if action == "enter" && !isVideoFullscreen {
                isVideoFullscreen = true; preFullscreenWidth = physicalWidth
                physicalWidth = min(2.4, physicalWidth * 1.50)
                physicalHeight = physicalWidth * (Float(screenHeight) / Float(baseWidth))
            } else if action == "exit" && isVideoFullscreen {
                isVideoFullscreen = false
                physicalWidth = preFullscreenWidth
                physicalHeight = physicalWidth * (Float(screenHeight) / Float(baseWidth))
            }
        } else if message.name == "spatialKeyboard", let dict = message.body as? [String: Any] {
            let txt = dict["text"] as? String ?? ""
            onOpenWebKeyboard?(id, txt)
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
    private let cameraDimOverlay = UIView()
    private let blackGlowFloor = SoftWhiteFloorGlowView()
    private let leftStage = UIView()
    private let rightStage = UIView()
    private let rightCameraBG = UIImageView()
    private let rightGlowFloor = SoftWhiteFloorGlowView()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // Right-eye web/video/photo mirror at EXACT same 960x540 scale as left eye!
    private let rightMirrorRoot = UIView()
    private let rightMirrorWeb = WKWebView(frame: .zero)
    private let rightMirrorVideo = SpatialVideoPlayerView()
    private let rightMirrorPhoto = UIImageView()
    private var lastSyncedURL: String = ""
    private var vrSyncTick = 0

    private let leftLensMask = CAShapeLayer()
    private let rightLensMask = CAShapeLayer()
    private let leftLensGlow = CAGradientLayer()
    private let rightLensGlow = CAGradientLayer()

    private let headTracker = HeadRotationTracker()
    private var displayLink: CADisplayLink?
    private var nodes: [UUID: SpatialWindowNode] = [:]
    private var activeNodeID: UUID?
    private var lastMode: EnvironmentMode = .ar
    private var lastRecenter = 0, lastVRRecenter = 0, lastBack = 0, lastForward = 0, lastReload = 0
    private var lastShowSettings = false
    private var lastShowKeyboard = false
    private var arRunning = false
    private var dragNodeID: UUID?
    private var resizeNodeID: UUID?
    private var resizeStartWidth: Float = 1.05
    private weak var stateRef: AppState?
    private var isVRMode = false
    private var vrIPD: Double = 0
    private var vrZoom: Double = 1.0
    private var vrLensCurve: Double = 0.42

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black; clipsToBounds = true
        leftStage.backgroundColor = .black; leftStage.clipsToBounds = true
        rightStage.backgroundColor = .black; rightStage.clipsToBounds = true; rightStage.isHidden = true; rightStage.isUserInteractionEnabled = false
        addSubview(leftStage); addSubview(rightStage)

        arView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain, .disableHDR, .disableFaceMesh, .disablePersonOcclusion]
        arView.session.delegate = self
        leftStage.addSubview(arView)

        cameraDimOverlay.backgroundColor = .black; cameraDimOverlay.alpha = 0; cameraDimOverlay.isUserInteractionEnabled = false
        leftStage.addSubview(cameraDimOverlay)

        blackGlowFloor.isHidden = true
        leftStage.addSubview(blackGlowFloor)

        // Right-eye background (real camera frame in AR mode, matching white glow floor in Black mode)
        rightCameraBG.contentMode = .scaleAspectFill; rightCameraBG.clipsToBounds = true; rightCameraBG.backgroundColor = .black
        rightStage.addSubview(rightCameraBG)
        rightGlowFloor.isHidden = true
        rightStage.addSubview(rightGlowFloor)

        // Right-eye mirror root with anchorPoint = .zero & position = .zero matching left eye!
        rightMirrorRoot.layer.anchorPoint = .zero
        rightMirrorRoot.layer.position = .zero
        rightMirrorRoot.backgroundColor = .clear
        rightMirrorRoot.layer.cornerRadius = 30; rightMirrorRoot.clipsToBounds = true
        rightMirrorWeb.isUserInteractionEnabled = false
        rightMirrorWeb.isOpaque = true; rightMirrorWeb.backgroundColor = .black
        rightMirrorWeb.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        rightMirrorWeb.isHidden = true
        rightMirrorVideo.isHidden = true
        rightMirrorPhoto.contentMode = .scaleAspectFill; rightMirrorPhoto.clipsToBounds = true; rightMirrorPhoto.isHidden = true
        rightMirrorRoot.addSubview(rightMirrorWeb); rightMirrorRoot.addSubview(rightMirrorVideo); rightMirrorRoot.addSubview(rightMirrorPhoto)
        rightStage.addSubview(rightMirrorRoot)

        [leftLensMask, rightLensMask].forEach {
            $0.fillRule = .evenOdd; $0.fillColor = UIColor.black.cgColor; $0.isHidden = true; layer.addSublayer($0)
        }
        [leftLensGlow, rightLensGlow].forEach {
            $0.type = .radial
            $0.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.65).cgColor]
            $0.locations = [0.0, 0.72, 1.0]; $0.startPoint = CGPoint(x: 0.5, y: 0.5); $0.endPoint = CGPoint(x: 1, y: 1)
            $0.isHidden = true; layer.addSublayer($0)
        }

        setupPS4Controller()
        let dl = CADisplayLink(target: self, selector: #selector(tick))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { displayLink?.invalidate(); arView.session.pause(); headTracker.stop(); NotificationCenter.default.removeObserver(self) }

    private func setupPS4Controller() {
        NotificationCenter.default.addObserver(self, selector: #selector(controllerChanged), name: .GCControllerDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(controllerChanged), name: .GCControllerDidDisconnect, object: nil)
        attachControllers()
    }
    @objc private func controllerChanged() { attachControllers() }
    private func attachControllers() {
        let list = GCController.controllers()
        Task { @MainActor in self.stateRef?.ps4Connected = !list.isEmpty }
        guard let gp = list.first?.extendedGamepad else { return }
        gp.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed, let aid = self?.activeNodeID { self?.nodes[aid]?.clickAtCursor() }
        }
        gp.buttonB.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in
                if self?.stateRef?.showPrimarySettings == true { self?.stateRef?.showPrimarySettings = false }
                else if self?.stateRef?.showGlassKeyboard == true { self?.stateRef?.showGlassKeyboard = false }
                else { self?.stateRef?.backTrigger &+= 1 }
            }
        }
        gp.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed { Task { @MainActor in self?.stateRef?.showPrimarySettings.toggle() } }
        }
        gp.buttonX.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed {
                Task { @MainActor in
                    guard let s = self?.stateRef else { return }
                    s.keyboardTargetsWebInput = false
                    s.keyboardText = s.urlInput
                    s.showGlassKeyboard.toggle()
                }
            }
        }
        gp.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed { Task { @MainActor in self?.stateRef?.recenterTrigger &+= 1 } }
        }
    }

    private func pollPS4Sticks() {
        guard let gp = GCController.controllers().first?.extendedGamepad, let aid = activeNodeID, let n = nodes[aid] else { return }
        let lx = gp.leftThumbstick.xAxis.value, ly = gp.leftThumbstick.yAxis.value
        if abs(lx) > 0.12 || abs(ly) > 0.12 {
            n.cursorNorm.x = max(0, min(1, n.cursorNorm.x + CGFloat(lx) * 0.018))
            n.cursorNorm.y = max(0, min(1, n.cursorNorm.y - CGFloat(ly) * 0.018))
            n.updateCursor(visible: true)
        }
        let rx = gp.rightThumbstick.xAxis.value, ry = gp.rightThumbstick.yAxis.value
        if abs(rx) > 0.14 || abs(ry) > 0.14 { n.scrollBy(dx: CGFloat(rx) * 18, dy: CGFloat(-ry) * 24) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        if isVRMode {
            leftStage.frame = CGRect(x: 0, y: 0, width: w * 0.5, height: h)
            rightStage.frame = CGRect(x: w * 0.5, y: 0, width: w * 0.5, height: h)
            rightStage.isHidden = false
            updateLens(leftLensMask, leftLensGlow, in: leftStage.frame)
            updateLens(rightLensMask, rightLensGlow, in: rightStage.frame)
            leftLensMask.isHidden = false; rightLensMask.isHidden = false
            leftLensGlow.isHidden = false; rightLensGlow.isHidden = false
        } else {
            leftStage.frame = bounds; rightStage.isHidden = true
            leftLensMask.isHidden = true; rightLensMask.isHidden = true
            leftLensGlow.isHidden = true; rightLensGlow.isHidden = true
        }
        arView.frame = leftStage.bounds
        cameraDimOverlay.frame = leftStage.bounds
        blackGlowFloor.frame = leftStage.bounds
        rightCameraBG.frame = rightStage.bounds
        rightGlowFloor.frame = rightStage.bounds
    }

    private func updateLens(_ mask: CAShapeLayer, _ glow: CAGradientLayer, in rect: CGRect) {
        let p = UIBezierPath(rect: rect)
        let inset = CGFloat(vrLensCurve) * 22.0
        let cr = CGFloat(vrLensCurve) * 68.0 + 26.0
        p.append(UIBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: cr))
        mask.path = p.cgPath; glow.frame = rect
    }

    func apply(state: AppState) {
        stateRef = state; activeNodeID = state.activeWindowID
        cameraDimOverlay.alpha = CGFloat(state.cameraDim)
        let vrChanged = isVRMode != state.isVRMode
        isVRMode = state.isVRMode; vrIPD = state.vrIPD; vrZoom = state.vrZoom; vrLensCurve = state.vrLensCurve
        if vrChanged { setNeedsLayout(); syncRightEyeSource() }

        if lastMode != state.environmentMode || (!arRunning && state.environmentMode == .ar) {
            lastMode = state.environmentMode; switchMode(state.environmentMode)
        }

        if lastShowSettings != state.showPrimarySettings {
            lastShowSettings = state.showPrimarySettings
            if let p = nodes.values.first(where: { $0.isPrimary }) { p.setSettingsVisible(state.showPrimarySettings) }
        }
        if lastShowKeyboard != state.showGlassKeyboard {
            lastShowKeyboard = state.showGlassKeyboard
            nodes.values.forEach { $0.setKeyboardVisible($0.id == activeNodeID && state.showGlassKeyboard) }
        }

        let validIDs = Set(state.windows.map { $0.id })
        for (id, node) in nodes where !validIDs.contains(id) {
            if let a = node.anchor { arView.session.remove(anchor: a) }
            node.videoView.stop(); node.rootView.removeFromSuperview(); nodes.removeValue(forKey: id)
        }
        for (idx, item) in state.windows.enumerated() {
            if let existing = nodes[item.id] {
                existing.loadIfNeeded(item: item, state: state)
                existing.updateStyle(mode: state.environmentMode, isActive: item.id == activeNodeID, wallSnapped: existing.isWallSnapped)
            } else {
                let n = SpatialWindowNode(item: item, state: state)
                n.virtualYawOffset = Float(idx) * 0.52 - (idx == 0 ? 0 : 0.25)
                n.onSelect = { [weak self] id in Task { @MainActor in self?.stateRef?.selectWindow(id: id) } }
                n.onClose = { [weak self] id in Task { @MainActor in self?.stateRef?.closeWindow(id: id) } }
                n.onToggleSettings = { [weak self] in Task { @MainActor in self?.stateRef?.showPrimarySettings.toggle() } }
                n.onOpenWebKeyboard = { [weak self] wid, txt in
                    Task { @MainActor in
                        guard let s = self?.stateRef else { return }
                        s.activeWindowID = wid
                        s.keyboardTargetsWebInput = true
                        s.keyboardText = txt
                        s.showGlassKeyboard = true
                    }
                }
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
        if let aid = activeNodeID, let n = nodes[aid], !n.webView.isHidden {
            if lastBack != state.backTrigger { lastBack = state.backTrigger; n.webView.goBack() }
            if lastForward != state.forwardTrigger { lastForward = state.forwardTrigger; n.webView.goForward() }
            if lastReload != state.reloadTrigger { lastReload = state.reloadTrigger; n.webView.reload() }
        }
    }

    private func syncRightEyeSource() {
        guard isVRMode, let aid = activeNodeID, let n = nodes[aid] else {
            rightMirrorWeb.isHidden = true; rightMirrorVideo.isHidden = true; rightMirrorPhoto.isHidden = true; return
        }
        rightMirrorRoot.bounds = CGRect(x: 0, y: 0, width: n.baseWidth, height: n.screenHeight)
        rightMirrorWeb.frame = rightMirrorRoot.bounds
        rightMirrorVideo.frame = rightMirrorRoot.bounds
        rightMirrorPhoto.frame = rightMirrorRoot.bounds

        if n.kind == .video {
            rightMirrorWeb.isHidden = true; rightMirrorPhoto.isHidden = true; rightMirrorVideo.isHidden = false
            rightMirrorVideo.sharedPlayer = n.videoView.sharedPlayer
        } else if n.kind == .photo {
            rightMirrorWeb.isHidden = true; rightMirrorVideo.isHidden = true; rightMirrorPhoto.isHidden = false
            rightMirrorPhoto.image = n.photoView.image
        } else {
            rightMirrorVideo.isHidden = true; rightMirrorPhoto.isHidden = true; rightMirrorWeb.isHidden = false
            let urlStr = n.webView.url?.absoluteString ?? ""
            if !urlStr.isEmpty && urlStr != lastSyncedURL, let u = URL(string: urlStr) {
                lastSyncedURL = urlStr; rightMirrorWeb.load(URLRequest(url: u))
            }
        }
    }

    private func syncRightEyePlayback() {
        guard isVRMode, let aid = activeNodeID, let n = nodes[aid], n.kind != .video && n.kind != .photo else { return }
        if let u = n.webView.url?.absoluteString, !u.isEmpty, u != lastSyncedURL, let url = URL(string: u) {
            lastSyncedURL = u; rightMirrorWeb.load(URLRequest(url: url)); return
        }
        n.webView.evaluateJavaScript("var v=document.querySelector('video'); v ? {t:v.currentTime, p:v.paused} : null;") { [weak self] res, _ in
            guard let dict = res as? [String: Any], let lt = dict["t"] as? Double, let paused = dict["p"] as? Bool else { return }
            self?.rightMirrorWeb.evaluateJavaScript("var v=document.querySelector('video'); if(v){v.muted=true; if(Math.abs(v.currentTime-\(lt))>0.65) v.currentTime=\(lt); if(\(paused ? "true" : "false")){v.pause();}else{v.play().catch(()=>{});}}")
        }
    }

    private func switchMode(_ mode: EnvironmentMode) {
        if mode == .ar {
            arView.isHidden = false; cameraDimOverlay.isHidden = false; blackGlowFloor.isHidden = true
            rightCameraBG.isHidden = false; rightGlowFloor.isHidden = true
            headTracker.stop()
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = [.horizontal, .vertical]
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { cfg.sceneReconstruction = .mesh }
            arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
            arRunning = true; nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
        } else {
            arView.session.pause(); arRunning = false
            arView.isHidden = true; cameraDimOverlay.isHidden = true; blackGlowFloor.isHidden = false
            rightCameraBG.isHidden = true; rightGlowFloor.isHidden = false
            nodes.values.forEach { $0.anchor = nil; $0.lastCorners.removeAll() }
            headTracker.start()
        }
    }

    private func placeNodeInFrontOfCamera(_ n: SpatialWindowNode) {
        guard let f = arView.session.currentFrame else { return }
        var t = matrix_identity_float4x4; t.columns.3.z = -2.05
        n.worldTransform = simd_mul(f.camera.transform, t)
        let a = ARAnchor(transform: n.worldTransform); n.anchor = a; arView.session.add(anchor: a)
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
            n.physicalWidth = max(0.45, min(2.4, resizeStartWidth + Float(g.translation(in: leftStage).x) * 0.004))
            n.physicalHeight = n.physicalWidth * (Float(n.screenHeight) / Float(n.baseWidth))
        }
        if g.state == .ended || g.state == .cancelled { resizeNodeID = nil }
    }

    @objc private func tick() {
        pollPS4Sticks()
        let w = leftStage.bounds.width, h = leftStage.bounds.height
        guard w > 10, h > 10 else { return }

        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if lastMode == .ar {
            guard let frame = arView.session.currentFrame else { return }
            let invCam = simd_inverse(frame.camera.transform)
            if isVRMode && (vrSyncTick % 2 == 0) {
                let ci = CIImage(cvPixelBuffer: frame.capturedImage)
                if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                    rightCameraBG.image = UIImage(cgImage: cg)
                }
            }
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
                          p.x.isFinite, p.y.isFinite, abs(p.x) < w * 4.0, abs(p.y) < h * 4.0 else { valid = false; break }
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
                    n.rootView.isHidden = false; n.rootView.layer.transform = mat
                } else { n.rootView.isHidden = true }
            }
        } else {
            headTracker.update()
            blackGlowFloor.updateOffset(yaw: headTracker.yawOffset, pitch: headTracker.pitchOffset)
            rightGlowFloor.updateOffset(yaw: headTracker.yawOffset, pitch: headTracker.pitchOffset)
            for n in nodes.values {
                let dx = CGFloat((n.virtualYawOffset - headTracker.yawOffset) * 520.0)
                let dy = CGFloat((headTracker.pitchOffset - n.virtualPitchOffset) * 420.0)
                let refW: CGFloat = (n.kind == .instagram) ? 0.56 : 1.05
                let baseS = CGFloat(n.physicalWidth / Float(refW)) * (isVRMode ? 0.42 : 0.70) * CGFloat(vrZoom)
                let s = max(0.26, min(1.3, baseS * (w / 900.0)))
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, (w - n.baseWidth * s)*0.5 + dx, (h - n.baseHeight * s)*0.44 + dy, 0)
                t = CATransform3DScale(t, s, s, 1)
                n.rootView.isHidden = false; n.rootView.layer.transform = t
            }
        }

        // Right-eye mirrors EXACT SAME transform & baseWidth×screenHeight as left eye!
        vrSyncTick &+= 1
        if isVRMode, let aid = activeNodeID, let n = nodes[aid] {
            var rt = n.rootView.layer.transform
            rt.m41 += CGFloat(vrIPD * 18.0)
            rightMirrorRoot.isHidden = n.rootView.isHidden
            rightMirrorRoot.bounds = CGRect(x: 0, y: 0, width: n.baseWidth, height: n.screenHeight)
            rightMirrorWeb.frame = rightMirrorRoot.bounds
            rightMirrorVideo.frame = rightMirrorRoot.bounds
            rightMirrorPhoto.frame = rightMirrorRoot.bounds
            rightMirrorRoot.layer.transform = rt
            if vrSyncTick % 45 == 0 { syncRightEyePlayback() }
        }
    }
}

struct SpatialARView: UIViewRepresentable {
    @ObservedObject var state: AppState
    func makeUIView(context: Context) -> SpatialAREngineView { SpatialAREngineView(frame: .zero) }
    func updateUIView(_ uiView: SpatialAREngineView, context: Context) { uiView.apply(state: state) }
}