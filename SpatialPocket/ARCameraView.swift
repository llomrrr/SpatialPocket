import SwiftUI
import UIKit
import ARKit
import RealityKit
import WebKit
import AVFoundation
import CoreMotion
import GameController
import Combine
import Photos
import ReplayKit
import Vision

// MARK: - 4-Corner Homography Solver (True 3D perspective CATransform3D)
enum HomographySolver {
    /// Exact closed form of rect (0,0,w,h) -> quad. Runs every frame for every window, so it must not allocate.
    static func computeTransform(width w: CGFloat, height h: CGFloat, quad q: ScreenQuad) -> CATransform3D? {
        guard w > 1, h > 1 else { return nil }
        let dx1 = q.tr.x - q.br.x, dy1 = q.tr.y - q.br.y
        let dx2 = q.bl.x - q.br.x, dy2 = q.bl.y - q.br.y
        let sx = q.tl.x - q.tr.x + q.br.x - q.bl.x
        let sy = q.tl.y - q.tr.y + q.br.y - q.bl.y
        let den = dx1 * dy2 - dx2 * dy1
        guard abs(den) > 1e-6 else { return nil } // edge-on or collapsed window
        let g = (sx * dy2 - dx2 * sy) / den
        let k = (dx1 * sy - sx * dy1) / den

        var t = CATransform3DIdentity
        t.m11 = (q.tr.x - q.tl.x + g * q.tr.x) / w
        t.m21 = (q.bl.x - q.tl.x + k * q.bl.x) / h
        t.m41 = q.tl.x
        t.m12 = (q.tr.y - q.tl.y + g * q.tr.y) / w
        t.m22 = (q.bl.y - q.tl.y + k * q.bl.y) / h
        t.m42 = q.tl.y
        t.m14 = g / w
        t.m24 = k / h
        return t
    }
}

/// One AR frame's camera, prepared once per tick and shared by every window.
private struct CameraView {
    let camera: ARCamera
    let orientation: UIInterfaceOrientation
    let size: CGSize
    let origin: SIMD3<Float>
    private let worldToCamera: simd_float4x4
    private let worldToView: simd_float4x4 // upright for the current screen orientation, unlike the camera's own axes

    init(camera: ARCamera, orientation: UIInterfaceOrientation, size: CGSize) {
        self.camera = camera
        self.orientation = orientation
        self.size = size
        let t = camera.transform.columns.3
        origin = SIMD3<Float>(t.x, t.y, t.z)
        worldToCamera = simd_inverse(camera.transform)
        worldToView = camera.viewMatrix(for: orientation)
    }

    /// nil when any corner is behind (or nearly at) the camera.
    func project(center: SIMD3<Float>, basis: SurfaceBasis, halfWidth: Float, halfHeight: Float) -> ScreenQuad? {
        let r = basis.right * halfWidth
        let u = basis.up * halfHeight
        func corner(_ p: SIMD3<Float>) -> CGPoint? {
            guard (worldToCamera * SIMD4<Float>(p.x, p.y, p.z, 1)).z <= -0.15 else { return nil }
            return camera.projectPoint(p, orientation: orientation, viewportSize: size)
        }
        guard let tl = corner(center - r + u), let tr = corner(center + r + u),
              let br = corner(center + r - u), let bl = corner(center - r - u) else { return nil }
        return ScreenQuad(tl: tl, tr: tr, br: br, bl: bl)
    }

    /// A world point as your ears meet it: +x right, +y up, -z ahead.
    func earPosition(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let v = worldToView * SIMD4<Float>(p.x, p.y, p.z, 1)
        return SIMD3<Float>(v.x, v.y, v.z)
    }

    /// World direction through a point of the eye's viewport. Uses the same viewport the windows are projected with
    /// (ARView's own raycast helpers assume the full, unsplit view, which is wrong in VR).
    func direction(through p: CGPoint) -> SIMD3<Float> {
        let proj = camera.projectionMatrix(for: orientation, viewportSize: size, zNear: 0.01, zFar: 100)
        let nx = Float(p.x / size.width) * 2 - 1
        let ny = 1 - Float(p.y / size.height) * 2
        let x: Float = (nx + proj.columns.2.x) / proj.columns.0.x
        let y: Float = (ny + proj.columns.2.y) / proj.columns.1.y
        let local = SIMD4<Float>(x, y, -1, 0)
        let world = simd_inverse(camera.viewMatrix(for: orientation)) * local
        return simd_normalize(SIMD3<Float>(world.x, world.y, world.z))
    }
}

// MARK: - Orientation-independent head tracker for OLED Black mode
final class HeadRotationTracker {
    private let motion = CMMotionManager()
    private var ref: (yaw: Float, pitch: Float)?
    private var startedAt: TimeInterval = 0
    private(set) var deltaYaw: Float = 0
    private(set) var deltaPitch: Float = 0
    private var isRunning = false

    func start() {
        guard !isRunning, motion.isDeviceMotionAvailable else { return }
        isRunning = true
        startedAt = ProcessInfo.processInfo.systemUptime
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    /// Leaving Black mode: the next start is centred again.
    func stop() {
        suspend()
        recenter()
    }

    /// App in background: sensor off, but windows stay where they are when it restarts.
    func suspend() {
        guard isRunning else { return }
        motion.stopDeviceMotionUpdates()
        isRunning = false
        ref = nil
    }

    func recenter() {
        ref = nil
        deltaYaw = 0
        deltaPitch = 0
    }

    func update() {
        // A sample from before this start belongs to the previous sensor frame.
        guard let dm = motion.deviceMotion, dm.timestamp >= startedAt else { return }
        // Camera direction (-device Z) in the gravity frame (Z up). Using only this vector keeps yaw/pitch
        // correct in landscape left/right and portrait; the old device-X/Y projection swapped/inverted them in landscape.
        let m = dm.attitude.rotationMatrix
        let yaw = atan2(Float(-m.m32), Float(-m.m31))
        let pitch = asin(max(-1, min(1, Float(-m.m33))))
        // Every sensor start picks a new arbitrary zero yaw, so the reference is rebuilt from the angles last shown.
        let r = ref ?? (yaw: yaw + deltaYaw, pitch: pitch - deltaPitch)
        ref = r
        deltaYaw = SurfaceBasis.wrap(r.yaw - yaw) // turning right = clockwise from above = yaw decreasing -> positive
        deltaPitch = pitch - r.pitch              // looking up -> positive
    }

    /// Head tilt toward a shoulder, right ear down = positive. Only sound uses it: Black windows stay level with the screen.
    func roll(_ orientation: UIInterfaceOrientation) -> Float {
        guard let g = motion.deviceMotion?.gravity else { return 0 }
        let up = SIMD2<Float>(Float(-g.x), Float(-g.y))
        guard simd_length(up) > 0.2 else { return 0 } // looking straight up or down: a tilt can't be told
        let screenUp: SIMD2<Float>
        switch orientation {
        case .landscapeRight: screenUp = SIMD2<Float>(1, 0)
        case .landscapeLeft: screenUp = SIMD2<Float>(-1, 0)
        case .portraitUpsideDown: screenUp = SIMD2<Float>(0, -1)
        default: screenUp = SIMD2<Float>(0, 1)
        }
        let screenRight = SIMD2<Float>(screenUp.y, -screenUp.x)
        return atan2(-simd_dot(up, screenRight), simd_dot(up, screenUp))
    }
}

// MARK: - Light on the invisible floor in OLED Black mode
/// One pool of light per window, lying on the floor in perspective. The floor's matte grain is black on black:
/// it only shows where light falls on it, so everywhere else stays pure #000000.
final class FloorGlowView: UIView {
    private final class Pool {
        let light = CAGradientLayer()
        let grain = CALayer()
        var strength: Float = 0
        var shown = SIMD4<Float>(repeating: 0) // colour and strength last drawn
    }

    private static let density: CGFloat = 220 // points per metre of floor
    private static let tile: CGFloat = 128
    private static let brightness: Float = 0.26
    private var pools: [UUID: Pool] = [:]

    /// Random specks of black, 0-55% opaque.
    private static let grainColor: CGColor = {
        let side = Int(FloorGlowView.tile)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<(side * side) { pixels[i * 4 + 3] = UInt8.random(in: 0...140) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let data = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: data, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return UIColor.clear.cgColor }
        return UIColor(patternImage: UIImage(cgImage: image)).cgColor
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Called every frame inside a transaction without animations. `place` nil fades the light out.
    func update(_ id: UUID, place: BlackRoom.Pool?, color: SIMD3<Float>) {
        guard let p = pools[id] ?? (place == nil ? nil : makePool(id)) else { return }
        p.strength += ((place?.strength ?? 0) - p.strength) * 0.14
        p.light.isHidden = p.strength < 0.01
        guard let place = place else { return }

        let side = (CGFloat(place.radius) * 2 * Self.density).rounded()
        if abs(p.light.bounds.width - side) > 2 { p.light.bounds = CGRect(x: 0, y: 0, width: side, height: side) }
        let w = p.light.bounds.width
        if let m = HomographySolver.computeTransform(width: w, height: w, quad: place.quad) { p.light.transform = m }
        // One tile larger than the pool on each side, so sliding it never uncovers an edge.
        let slide = (CGFloat(place.travel) * Self.density).truncatingRemainder(dividingBy: Self.tile)
        p.grain.frame = CGRect(x: -Self.tile - slide, y: -Self.tile, width: w + Self.tile * 2, height: w + Self.tile * 2)

        let next = SIMD4<Float>(color.x, color.y, color.z, p.strength)
        guard simd_distance(next, p.shown) > 0.004 else { return }
        p.shown = next
        let tint = UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
        p.light.colors = [1, 0.44, 0.12, 0].map { (fall: Float) -> CGColor in
            tint.withAlphaComponent(CGFloat(Self.brightness * p.strength * fall)).cgColor
        }
    }

    func remove(_ id: UUID) { pools.removeValue(forKey: id)?.light.removeFromSuperlayer() }

    private func makePool(_ id: UUID) -> Pool {
        let p = Pool()
        p.light.type = .radial
        p.light.startPoint = CGPoint(x: 0.5, y: 0.5)
        p.light.endPoint = CGPoint(x: 1, y: 1)
        p.light.locations = [0, 0.4, 0.75, 1]
        p.light.anchorPoint = .zero
        p.light.position = .zero
        p.grain.backgroundColor = Self.grainColor
        p.light.addSublayer(p.grain)
        layer.addSublayer(p.light)
        pools[id] = p
        return p
    }
}

/// The colour a picture gives off at its edges, from an 8x8 thumbnail.
enum EdgeLight {
    private static let side = 8

    static func color(of image: CGImage) -> SIMD3<Float>? {
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var sum = SIMD3<Float>(repeating: 0)
        var n: Float = 0
        for y in 0..<side {
            for x in 0..<side where x == 0 || y == 0 || x == side - 1 || y == side - 1 {
                let i = (y * side + x) * 4
                sum += SIMD3<Float>(Float(px[i]), Float(px[i + 1]), Float(px[i + 2])) / 255
                n += 1
            }
        }
        let c = sum / n
        let gray = (c.x + c.y + c.z) / 3
        let vivid = SIMD3<Float>(repeating: gray) + (c - SIMD3<Float>(repeating: gray)) * 1.4 // averaging washes colours out
        return simd_clamp(vivid, SIMD3<Float>(repeating: 0.04), SIMD3<Float>(repeating: 1))
    }

    private static let gpu = CIContext(options: [.cacheIntermediates: false])

    static func color(of buffer: CVPixelBuffer) -> SIMD3<Float>? {
        let full = CIImage(cvPixelBuffer: buffer)
        guard full.extent.width > 0, full.extent.height > 0 else { return nil }
        let small = full.transformed(by: CGAffineTransform(scaleX: 16 / full.extent.width, y: 16 / full.extent.height))
        return gpu.createCGImage(small, from: CGRect(x: 0, y: 0, width: 16, height: 16)).flatMap { color(of: $0) }
    }
}

// MARK: - Dynamic Optical Dual-Lens Overlay (Curve slider actually bends lenses!)
final class VRLensOverlayView: UIView {
    // The black surround is the shape itself: masking a full-screen view costs an offscreen pass every frame.
    override class var layerClass: AnyClass { CAShapeLayer.self }
    var curveAmount: CGFloat = 0.16 { didSet { if curveAmount != oldValue { setNeedsLayout() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        guard let shape = layer as? CAShapeLayer else { return }
        shape.fillRule = .evenOdd
        shape.fillColor = UIColor.black.cgColor
        shape.contentsScale = UIScreen.main.scale
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(rect: bounds)
        let halfW = bounds.width * 0.5
        let radius: CGFloat = 28.0 + curveAmount * 260.0
        let inset: CGFloat = 6.0 + curveAmount * 36.0
        let leftRect = CGRect(x: inset, y: inset, width: max(40, halfW - inset * 2), height: max(40, bounds.height - inset * 2))
        let rightRect = CGRect(x: halfW + inset, y: inset, width: max(40, halfW - inset * 2), height: max(40, bounds.height - inset * 2))
        path.append(UIBezierPath(roundedRect: leftRect, cornerRadius: radius))
        path.append(UIBezierPath(roundedRect: rightRect, cornerRadius: radius))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (layer as? CAShapeLayer)?.path = path.cgPath
        CATransaction.commit()
    }
}

// MARK: - Main AR / Black / VR Engine (Full v2.4.5 Release)
struct SpatialAREngineView: UIViewRepresentable {
    @EnvironmentObject var appState: AppState

    func makeCoordinator() -> Coordinator { Coordinator(appState: appState) }

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: UIScreen.main.bounds)
        host.backgroundColor = .black
        context.coordinator.setup(in: host)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.syncFromState()
    }

    final class Coordinator: NSObject, ARSessionDelegate, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        let appState: AppState
        private var cancellables = Set<AnyCancellable>()

        private weak var containerView: UIView?
        private let leftEye = UIView()
        private let arView = ARView(frame: .zero)
        private let leftDimView = UIView()
        private let leftGlowFloor = FloorGlowView()
        private let leftStage = UIView()

        // Pure live-screen copy on Right Eye (ReplayKit left-half crop!)
        // Right eye = left half of the ReplayKit screen frame: a full-screen-sized layer inside a half-width
        // clipping view, so the GPU shows the copy directly (no CPU crop, no main-thread hop, no fps cap).
        private let rightEyeView = UIView()
        private let rightEyeLayer = AVSampleBufferDisplayLayer()
        private let vrLensOverlay = VRLensOverlayView()
        private var isCapturingVR = false

        // PC Share QR scan (main thread only, except the Vision request itself)
        private var isScanningQR = false
        private var arPaused = false
        private var qrBusy = false
        private var qrFrameCount = 0
        private var envBeforeScan: ViewEnvironmentMode?
        private let qrQueue = DispatchQueue(label: "sp.qr")
        private let scanOverlay = UIView()
        private let scanBox = UIView()
        private let scanLabel = UILabel()

        private let headTracker = HeadRotationTracker()
        private var displayLink: CADisplayLink?
        private var isInBackground = false
        private var nodes: [UUID: SpatialWindowNode] = [:]
        private var primaryNode: SpatialWindowNode? { nodes.values.first(where: { $0.model.isPrimary }) }

        // Home (app icons + Settings): its own 3D panel above the windows, which keep running behind it.
        private let homeNode = SpatialWindowNode(model: SpatialWindowModel(isPrimary: true, kind: .web(url: ""), title: "Home"))
        private let home = HomePanelView(store: ShortcutStore())
        private let backBtn = UIButton(type: .custom)
        private let homeStage = UIView()
        private let veil = UIVisualEffectView(effect: nil)
        private var homeAnimator: UIViewPropertyAnimator?
        private var homeShown = false
        private var lastHomeSync: TimeInterval = 0
        private var homeAwaitsCamera = false

        // One keyboard: it moves under whichever window is being typed in.
        private let keyboard = GlassKeyboardView(frame: CGRect(x: 0, y: 0, width: 820, height: 300))

        private let spatialAudio = SpatialAudioEngine()
        private var isMicSession = false
        private var micAskedAt: TimeInterval = -100
        private var lastAnchorCheck: TimeInterval = 0

        // Inputs of the last eye layout, to skip identical passes
        private struct EyeLayout: Equatable {
            let bounds: CGRect
            let vr: Bool
            let ipd: CGFloat
            let curve: CGFloat
        }
        private var lastEyeLayout: EyeLayout?

        // Window being dragged: where its centre should be on screen, plus the wall found behind that point
        private var drag: (id: UUID, point: CGPoint)?
        private var wall: (point: SIMD3<Float>, normal: SIMD3<Float>)?
        private var lastWallProbe: TimeInterval = 0
        private var resizeStart: (scale: CGFloat, distance: CGFloat) = (1, 1)
        private var tiltsPitch = false

        // PS4 cursor moves freely across entire rootView (screen + settings + bar + 3D keyboard)
        private let cursorDot = UIView()
        private var cursorWinPt = CGPoint(x: 480, y: 270)
        private var ps4Controller: GCController?
        private var lastButtonTime: TimeInterval = 0

        // Runs at document START so sites detect it: every fullscreen API (desktop requestFullscreen, iPhone
        // video.webkitEnterFullscreen) becomes "fill this window" inside the page, so the site's own button works.
        private let fullscreenShimJS = """
        (function(){
          if (window.__spFsInit) return;
          window.__spFsInit = true;
          // Loose label matches are limited to real buttons: a video titled "Fullscreen ..." carries the same label.
          var BUTTONS = '.ytp-fullscreen-button, .fullscreen-icon, .player-controls-bottom button[aria-label*="full" i], [aria-label*="Enter full screen" i], [aria-label*="Exit full screen" i], button[aria-label*="fullscreen" i], [role="button"][aria-label*="fullscreen" i]';
          var CHROME = ['ytm-mobile-topbar-renderer', 'ytm-single-column-watch-next-results-renderer', '#secondary', '#related', 'ytm-pivot-bar-renderer', '.ytp-chrome-top'];
          var box = null, asked = null, marked = [], changedAt = 0, timer = 0;

          function post(m){ try { window.webkit.messageHandlers.spatialFS.postMessage(m); } catch(_){} }
          function fire(el){
            if (!el || !el.isConnected) el = document;
            el.dispatchEvent(new Event('fullscreenchange', {bubbles:true}));
            el.dispatchEvent(new Event('webkitfullscreenchange', {bubbles:true}));
            window.dispatchEvent(new Event('resize'));
          }
          function addStyle(){
            if (document.getElementById('sp-fs-style')) return;
            var full = 'inset:0!important; margin:0!important; padding:0!important; max-width:none!important; max-height:none!important; transform:none!important;';
            var st = document.createElement('style');
            st.id = 'sp-fs-style';
            st.textContent =
              'html.sp-fs, html.sp-fs body { overflow:hidden!important; background:#000!important; }' +
              // Everything inherits hidden; only the player opts back in. That covers headers and sidebars we can't name.
              'html.sp-fs body { visibility:hidden!important; }' +
              CHROME.map(function(c){ return 'html.sp-fs ' + c + ':not(.sp-fs-up)'; }).join(',') + ' { display:none!important; }' +
              // A transformed or contained ancestor would trap position:fixed inside itself.
              '.sp-fs-up, .sp-fs-in { transform:none!important; filter:none!important; perspective:none!important; contain:none!important; container-type:normal!important; will-change:auto!important; clip-path:none!important; overflow:visible!important; }' +
              '.sp-fs-up { z-index:2147483647!important; opacity:1!important; }' +
              '.sp-fs-el { position:fixed!important; ' + full + ' width:100vw!important; height:100vh!important; z-index:2147483647!important; background:#000!important; object-fit:contain!important; visibility:visible!important; opacity:1!important; }' +
              '.sp-fs-el #player, .sp-fs-el .html5-video-player, .sp-fs-el .html5-video-container { position:absolute!important; ' + full + ' width:100%!important; height:100%!important; }' +
              // No z-index here: the site's own controls must stay on top of the picture, or there's no way out.
              '.sp-fs-el video { position:fixed!important; ' + full + ' width:100vw!important; height:100vh!important; object-fit:contain!important; background:#000!important; }';
            (document.head || document.documentElement).appendChild(st);
          }
          function mainVideo(scope){
            var best = null, size = -1;
            scope.querySelectorAll('video').forEach(function(v){
              var r = v.getBoundingClientRect(), a = r.width * r.height;
              if (a > size) { best = v; size = a; }
            });
            return best;
          }
          // What actually fills the window: the player with its controls, not the bare video and not the whole page.
          function playerFor(el){
            var page = el === document.documentElement || el === document.body || el.matches('ytd-app, ytm-app');
            var v = el.tagName === 'VIDEO' ? el : (page ? mainVideo(el) : null);
            if (page && !v) return null;
            var at = v || el;
            return at.closest('#player-container-id') || at.closest('.html5-video-player')
              || (v && v.parentElement !== document.body ? v.parentElement : at);
          }
          function mark(el, c){ el.classList.add(c); marked.push([el, c]); }
          function clear(){ marked.forEach(function(m){ m[0].classList.remove(m[1]); }); marked = []; }
          function style(){
            var p, v = mainVideo(box);
            addStyle();
            mark(box, 'sp-fs-el');
            for (p = box.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) mark(p, 'sp-fs-up');
            for (p = v && v.parentElement; p && p !== box; p = p.parentElement) mark(p, 'sp-fs-in');
            mark(document.documentElement, 'sp-fs');
          }
          function enter(el){
            if (!el || asked) return Promise.resolve();
            asked = el;
            changedAt = Date.now();
            box = playerFor(el);
            if (box) {
              style();
              // The player can be thrown away under us (navigation inside the site): never leave a black page behind.
              timer = setInterval(function(){ if (!box.isConnected || !(box.tagName === 'VIDEO' || box.querySelector('video'))) exit(); }, 1000);
            }
            post('enter');
            fire(el);
            return Promise.resolve();
          }
          function exit(){
            var el = asked;
            if (!el) return Promise.resolve();
            asked = null; box = null;
            changedAt = Date.now();
            clearInterval(timer);
            clear();
            post('exit');
            fire(el);
            return Promise.resolve();
          }

          Element.prototype.requestFullscreen = function(){ return enter(this); };
          Element.prototype.webkitRequestFullscreen = Element.prototype.requestFullscreen;
          Element.prototype.webkitRequestFullScreen = Element.prototype.requestFullscreen;
          // iPhone's video-only API has no "exit" button of its own here, so a second call means leave.
          HTMLVideoElement.prototype.webkitEnterFullscreen = function(){
            if (asked) { if (Date.now() - changedAt > 500) exit(); return; }
            enter(this);
            this.dispatchEvent(new Event('webkitbeginfullscreen', {bubbles:true}));
          };
          HTMLVideoElement.prototype.webkitEnterFullScreen = HTMLVideoElement.prototype.webkitEnterFullscreen;
          HTMLVideoElement.prototype.webkitExitFullscreen = exit;
          HTMLVideoElement.prototype.webkitExitFullScreen = exit;
          document.exitFullscreen = exit;
          document.webkitExitFullscreen = exit;
          document.webkitCancelFullScreen = exit;
          function getter(proto, name, fn){ try { Object.defineProperty(proto, name, {get: fn, configurable: true}); } catch(_){} }
          ['fullscreenElement', 'webkitFullscreenElement', 'webkitCurrentFullScreenElement'].forEach(function(n){ getter(Document.prototype, n, function(){ return asked; }); });
          ['fullscreenEnabled', 'webkitFullscreenEnabled'].forEach(function(n){ getter(Document.prototype, n, function(){ return true; }); });
          ['fullscreen', 'webkitIsFullScreen'].forEach(function(n){ getter(Document.prototype, n, function(){ return !!asked; }); });
          getter(HTMLVideoElement.prototype, 'webkitDisplayingFullscreen', function(){ return asked === this; });

          // Fallback: if the site's own button did nothing through the APIs above, switch for it.
          document.addEventListener('click', function(e){
            var b = e.target && e.target.closest && e.target.closest(BUTTONS);
            if (!b || b.querySelector('video')) return;
            setTimeout(function(){
              if (Date.now() - changedAt < 700) return;
              if (asked) exit(); else { var v = mainVideo(document); if (v) enter(v); }
            }, 120);
          }, true);
          document.addEventListener('keydown', function(e){ if (e.key === 'Escape') exit(); }, true);
          window.addEventListener('popstate', exit);
        })();
        """

        private let injectedJS = """
        (function(){
          if (window.__spInit) return;
          window.__spInit = true;
          // Live collection + patch-once: YouTube mutates its page constantly, so this must cost nothing when no video is new.
          var videos = document.getElementsByTagName('video');
          function patchVideos(){
            for (var i = 0; i < videos.length; i++) {
              var v = videos[i];
              if (v.__spInline) continue;
              v.__spInline = true;
              v.setAttribute('playsinline','');
              v.setAttribute('webkit-playsinline','');
              v.playsInline = true;
            }
          }
          patchVideos();
          new MutationObserver(patchVideos).observe(document.documentElement, {childList:true, subtree:true});

          function isEditable(el){
            if (!el) return false;
            var tag = (el.tagName || '').toUpperCase();
            return tag === 'INPUT' || tag === 'TEXTAREA' || el.isContentEditable;
          }
          function lockInput(el){
            try {
              el.setAttribute('inputmode', 'none');
              el.setAttribute('autocomplete', 'off');
              window.__spActiveInput = el;
              var val = (el.value !== undefined) ? el.value : (el.textContent || '');
              window.webkit.messageHandlers.spatialKeyboard.postMessage({action:'open', value: val});
            } catch(_){}
          }
          document.addEventListener('focusin', function(e){ if (isEditable(e.target)) lockInput(e.target); }, true);
          document.addEventListener('click', function(e){
            var t = e.target;
            if (isEditable(t)) lockInput(t);
            else if (t && t.closest) {
              var ed = t.closest('input, textarea, [contenteditable="true"], #search-input');
              if (ed) lockInput(ed);
            }
          }, true);

          window.__spType = function(ch){
            var el = window.__spActiveInput || document.activeElement;
            if (!el) return;
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
              var setter = Object.getOwnPropertyDescriptor(el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value').set;
              setter.call(el, (el.value || '') + ch);
              el.dispatchEvent(new Event('input', {bubbles:true}));
            } else { document.execCommand('insertText', false, ch); }
          };
          window.__spBackspace = function(){
            var el = window.__spActiveInput || document.activeElement;
            if (!el) return;
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
              var v = el.value || '';
              if (v.length > 0) {
                var setter = Object.getOwnPropertyDescriptor(el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value').set;
                setter.call(el, v.slice(0, -1));
                el.dispatchEvent(new Event('input', {bubbles:true}));
              }
            } else { document.execCommand('delete'); } // rich editors such as Gemini's prompt box
          };
          window.__spSubmit = function(){
            var el = window.__spActiveInput || document.activeElement;
            if (!el) return;
            el.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true}));
            el.dispatchEvent(new KeyboardEvent('keyup', {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true}));
            var form = el.closest && el.closest('form');
            if (form) { form.requestSubmit ? form.requestSubmit() : form.submit(); }
          };
        })();
        """

        init(appState: AppState) {
            self.appState = appState
            super.init()
            appState.recenterTrigger.sink { [weak self] in self?.recenterAll() }.store(in: &cancellables)
            appState.toggleHomeTrigger.sink { [weak self] in self?.toggleHome() }.store(in: &cancellables)
            appState.toggleKeyboardTrigger.sink { [weak self] in self?.toggleKeyboard() }.store(in: &cancellables)
            appState.settingsChangedTrigger.sink { [weak self] in self?.syncFromState() }.store(in: &cancellables)
            setupGameController()
        }

        func setup(in host: UIView) {
            containerView = host
            host.backgroundColor = .black

            leftEye.backgroundColor = .black
            leftEye.clipsToBounds = true
            host.addSubview(leftEye)

            arView.automaticallyConfigureSession = false
            arView.environment.background = .cameraFeed()
            // ARView draws only the camera feed (windows are UIKit), so skip RealityKit's post-processing cost.
            arView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableHDR,
                                    .disableGroundingShadows, .disablePersonOcclusion,
                                    .disableCameraGrain, .disableAREnvironmentLighting]
            leftEye.addSubview(arView)

            leftDimView.backgroundColor = .black
            leftDimView.isUserInteractionEnabled = false
            leftEye.addSubview(leftDimView)

            leftGlowFloor.alpha = 0
            leftEye.addSubview(leftGlowFloor)

            leftStage.backgroundColor = .clear
            leftEye.addSubview(leftStage)

            veil.isHidden = true
            veil.isUserInteractionEnabled = false
            leftEye.addSubview(veil)
            homeStage.isHidden = true
            leftEye.addSubview(homeStage)

            rightEyeView.backgroundColor = .black
            rightEyeView.clipsToBounds = true
            rightEyeView.isUserInteractionEnabled = false
            rightEyeView.isHidden = true
            rightEyeLayer.videoGravity = .resize
            rightEyeView.layer.addSublayer(rightEyeLayer)
            host.addSubview(rightEyeView)

            vrLensOverlay.isHidden = true
            host.addSubview(vrLensOverlay)

            scanOverlay.isHidden = true
            scanOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.25)
            scanBox.layer.borderColor = UIColor.white.cgColor
            scanBox.layer.borderWidth = 3
            scanBox.layer.cornerRadius = 28
            scanBox.isUserInteractionEnabled = false
            scanOverlay.addSubview(scanBox)
            scanLabel.text = "Point at the QR code on your PC\nTap or press ○ to cancel"
            scanLabel.numberOfLines = 2
            scanLabel.textAlignment = .center
            scanLabel.textColor = .white
            scanLabel.font = .systemFont(ofSize: 17, weight: .semibold)
            scanOverlay.addSubview(scanLabel)
            scanOverlay.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cancelPCScan)))
            leftEye.addSubview(scanOverlay)

            cursorDot.frame = CGRect(x: 0, y: 0, width: 16, height: 16)
            cursorDot.backgroundColor = UIColor.white.withAlphaComponent(0.95)
            cursorDot.layer.cornerRadius = 8
            cursorDot.layer.borderWidth = 2
            cursorDot.layer.borderColor = UIColor.systemCyan.cgColor
            cursorDot.layer.shadowColor = UIColor.systemCyan.cgColor
            cursorDot.layer.shadowRadius = 8
            cursorDot.layer.shadowOpacity = 0.9
            cursorDot.layer.shadowOffset = .zero
            cursorDot.layer.shadowPath = UIBezierPath(ovalIn: cursorDot.bounds).cgPath
            cursorDot.isUserInteractionEnabled = false
            cursorDot.isHidden = true
            leftEye.addSubview(cursorDot)

            AppAudio.configure(recording: false)
            setupHome()
            setupKeyboard()
            startAR()
            syncFromState()

            let proxy = DisplayLinkProxy { [weak self] in
                self?.onTick()
                return self != nil
            }
            let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.fire(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link

            NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
                .sink { [weak self] _ in self?.enterBackground() }.store(in: &cancellables)
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.leaveBackground() }.store(in: &cancellables)
        }

        /// ARKit interrupts and resumes its own session; everything else we run is stopped here.
        private func enterBackground() {
            isInBackground = true
            displayLink?.isPaused = true
            headTracker.suspend()
            stopVRCaptureIfNeeded()
        }

        private func leaveBackground() {
            guard isInBackground else { return } // also fires after alerts and Control Center
            isInBackground = false
            displayLink?.isPaused = false
            syncFromState()
        }

        private func setupHome() {
            homeNode.physicalWidth = 1.45
            homeNode.rootView.layer.anchorPoint = .zero
            homeNode.rootView.layer.position = .zero
            homeNode.setSize(HomePanelView.size)
            homeNode.rootView.addSubview(home)
            homeStage.addSubview(homeNode.rootView)

            backBtn.frame = CGRect(x: HomePanelView.size.width * 0.5 - 32, y: HomePanelView.size.height + 20, width: 64, height: 64)
            backBtn.setImage(UIImage(systemName: "macwindow", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)), for: .normal)
            backBtn.accessibilityLabel = "Back to Screen"
            backBtn.tintColor = .white
            backBtn.layer.cornerRadius = 32
            backBtn.layer.borderWidth = 1
            backBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.3).cgColor
            backBtn.clipsToBounds = true
            let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
            glass.frame = backBtn.bounds
            glass.isUserInteractionEnabled = false
            backBtn.insertSubview(glass, at: 0)
            if let icon = backBtn.imageView { backBtn.bringSubviewToFront(icon) }
            backBtn.alpha = 0
            backBtn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleBtnHover(_:))))
            backBtn.addAction(UIAction { [weak self] _ in self?.closeHome() }, for: .touchUpInside)
            homeNode.rootView.addSubview(backBtn)

            home.onAction = { [weak self] act in self?.handleHomeAction(act) }
            home.onOpenShortcut = { [weak self] s in self?.appState.openWeb(s.url.absoluteString, title: s.title) }
            home.onTyping = { [weak self] in
                guard let self = self else { return }
                let typing = self.home.page == .addShortcut
                if self.appState.keyboardVisible != typing { self.appState.keyboardVisible = typing }
                self.backBtn.isHidden = typing
                self.updateKeyboardVisibility()
                if typing { self.keyboard.setPreviewText(self.home.typedText) }
            }
            home.settings.onSlider = { [weak self] kind, v in
                guard let self = self else { return }
                switch kind {
                case .brightness: self.appState.cameraDim = 1 - v; self.syncFromState()
                case .eyeGap: self.appState.vrIPD = CGFloat(v); self.layoutEyes()
                case .vrSize: self.appState.vrScale = CGFloat(v)
                case .lensCurve: self.appState.vrCurve = CGFloat(v); self.layoutEyes()
                case .screenCurve:
                    self.appState.screenCurve = CGFloat(v)
                    for node in self.nodes.values where !node.isMorphing {
                        node.applyCurve(CGFloat(v), keyboardFrame: self.keyboardFrame(on: node))
                    }
                }
            }
        }

        private func setupKeyboard() {
            keyboard.alpha = 0
            keyboard.isHidden = true
            keyboard.onType = { [weak self] ch in
                guard let self = self else { return }
                if self.homeShown { self.home.typeText(ch) } else { self.sendTextToActiveWeb(ch) }
            }
            keyboard.onBackspace = { [weak self] in
                guard let self = self else { return }
                if self.homeShown { self.home.backspace() } else { self.sendBackspaceToActiveWeb() }
            }
            keyboard.onSubmit = { [weak self] in
                guard let self = self else { return }
                if self.homeShown { self.home.submit() } else { self.sendSubmitToActiveWeb() }
            }
            keyboard.onDismiss = { [weak self] in
                guard let self = self else { return }
                if self.homeShown { self.home.show(.apps) } else { self.appState.keyboardVisible = false }
                self.syncFromState()
            }
        }

        /// The window the keys go to: Home while a shortcut is being added, else the web window in use.
        private var keyboardNode: SpatialWindowNode? { homeShown ? homeNode : (activeWebNode() ?? primaryNode) }

        private func placeKeyboard() {
            guard let node = keyboardNode else { return }
            if keyboard.superview !== node.rootView {
                node.rootView.addSubview(keyboard)
                node.rootView.superview?.bringSubviewToFront(node.rootView) // another window must not cover the keys
                refreshShadows()
            }
            if node === homeNode {
                keyboard.frame.origin = HomePanelView.keyboardOrigin
            } else {
                keyboard.frame.origin = CGPoint(x: (node.baseWidth - keyboard.bounds.width) * 0.5, y: node.screenHeight + 58)
            }
        }

        private func keyboardFrame(on node: SpatialWindowNode) -> CGRect? {
            appState.keyboardVisible && keyboard.superview === node.rootView ? keyboard.frame : nil
        }

        private func refreshShadows() {
            for node in nodes.values where !node.isMorphing { node.updateShadow(keyboardFrame: keyboardFrame(on: node)) }
        }

        private func startAR() {
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = [.horizontal, .vertical]
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                cfg.sceneReconstruction = .mesh
            }
            cfg.isLightEstimationEnabled = false // nothing 3D is lit, so don't pay for it every frame
            arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
        }

        // MARK: - ReplayKit Live Screen Copy (Left Half -> Right Half)
        private func startVRCaptureIfNeeded() {
            guard !isCapturingVR, !isInBackground else { return }
            let recorder = RPScreenRecorder.shared()
            recorder.isMicrophoneEnabled = false
            isCapturingVR = true
            recorder.startCapture(handler: { [weak self] sampleBuffer, bufferType, _ in
                // ReplayKit calls this off the main thread: read a plain flag, never @MainActor AppState.
                guard let self = self, bufferType == .video, self.isCapturingVR else { return }
                _ = self.rightEyeLayer.enqueueLive(sampleBuffer)
            }, completionHandler: { [weak self] err in
                if err != nil {
                    DispatchQueue.main.async { self?.isCapturingVR = false }
                }
            })
        }

        private func stopVRCaptureIfNeeded() {
            guard isCapturingVR else { return }
            isCapturingVR = false
            rightEyeLayer.clearLive()
            RPScreenRecorder.shared().stopCapture { _ in }
        }

        private func layoutEyes() {
            guard let host = containerView else { return }
            let bounds = host.bounds
            let vr = appState.isVRMode
            let layout = EyeLayout(bounds: bounds, vr: vr, ipd: appState.vrIPD, curve: appState.vrCurve)
            guard layout != lastEyeLayout else { return }
            lastEyeLayout = layout
            nodes.values.forEach { $0.invalidate() }
            homeNode.invalidate()

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            vrLensOverlay.frame = bounds
            vrLensOverlay.curveAmount = appState.vrCurve

            if vr {
                let halfW = bounds.width * 0.5
                leftEye.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
                rightEyeView.frame = CGRect(x: halfW + appState.vrIPD, y: 0, width: halfW, height: bounds.height)
                rightEyeLayer.frame = CGRect(origin: .zero, size: bounds.size) // only its left half fits the view
                rightEyeView.isHidden = false
                vrLensOverlay.isHidden = false
            } else {
                leftEye.frame = bounds
                rightEyeView.isHidden = true
                vrLensOverlay.isHidden = true
            }

            arView.frame = leftEye.bounds
            leftDimView.frame = leftEye.bounds
            leftStage.frame = leftEye.bounds
            veil.frame = leftEye.bounds
            homeStage.frame = leftEye.bounds
            leftGlowFloor.frame = leftEye.bounds
            scanOverlay.frame = leftEye.bounds
            let boxSide = min(leftEye.bounds.width, leftEye.bounds.height) * 0.5
            scanBox.frame = CGRect(x: (leftEye.bounds.width - boxSide) * 0.5, y: (leftEye.bounds.height - boxSide) * 0.5 - 20,
                                   width: boxSide, height: boxSide)
            scanLabel.frame = CGRect(x: 0, y: scanBox.frame.maxY + 14, width: leftEye.bounds.width, height: 48)
            CATransaction.commit()
        }

        func syncFromState() {
            guard containerView != nil else { return }
            layoutEyes()

            if appState.isVRMode { startVRCaptureIfNeeded() } else { stopVRCaptureIfNeeded() }

            let isBlack = (appState.envMode == .black)
            if isBlack {
                if !arPaused { arView.session.pause(); arPaused = true }
                if !isInBackground { headTracker.start() }
                arView.isHidden = true
                leftGlowFloor.alpha = 1
                drag = nil
                nodes.values.forEach { $0.isHeld = false } // a drag in progress ends without its last event
            } else {
                headTracker.stop()
                arView.isHidden = false
                leftGlowFloor.alpha = 0
                // pause() keeps the configuration, so a nil check alone never resumes the camera after Black mode.
                if arPaused, let cfg = arView.session.configuration {
                    arPaused = false
                    homeAwaitsCamera = homeShown
                    arView.session.run(cfg)
                } else if arView.session.configuration == nil {
                    startAR()
                }
            }

            leftDimView.alpha = isBlack ? 0 : CGFloat(appState.cameraDim)

            let currentIds = Set(appState.windows.map { $0.id })
            for (id, node) in nodes where !currentIds.contains(id) {
                if drag?.id == id { drag = nil }
                if let anc = node.anchor { arView.session.remove(anchor: anc) }
                if let voice = node.voice { spatialAudio.remove(voice) }
                leftGlowFloor.remove(id)
                node.teardown()
                nodes.removeValue(forKey: id)
            }

            for model in appState.windows where nodes[model.id] == nil {
                let node = buildNode(for: model)
                nodes[model.id] = node
                leftStage.addSubview(node.rootView)
            }

            for node in nodes.values {
                node.gearBtn.isHidden = !node.model.isPrimary
                node.homeBtn.isHidden = node.model.isPrimary
                node.tiltStrips.forEach { $0.isHidden = !appState.tiltEnabled }
            }
            syncSettings()
            updateHomeVisibility()
            updateKeyboardVisibility()
            updateAudioSession()
        }

        private func buildNode(for model: SpatialWindowModel) -> SpatialWindowNode {
            let node = SpatialWindowNode(model: model)

            switch model.kind {
            case .web(_, let isPortrait):
                let size = isPortrait ? SpatialWindowNode.portrait : SpatialWindowNode.landscape
                node.baseWidth = size.width
                node.screenHeight = size.height
                node.physicalWidth = isPortrait ? 0.72 : 1.45
            case .gallery, .pcStream:
                break // 16:9, the default
            case .localMedia(_, _, let aspect):
                let safeAspect = max(0.35, min(2.8, aspect))
                if safeAspect < 1.0 {
                    node.screenHeight = 760
                    node.baseWidth = round(node.screenHeight * safeAspect)
                    node.physicalWidth = Float(1.20 * safeAspect)
                } else {
                    node.baseWidth = 960
                    node.screenHeight = round(node.baseWidth / safeAspect)
                    node.physicalWidth = 1.45
                }
            }

            node.rootView.layer.anchorPoint = .zero
            node.rootView.layer.position = .zero
            let size = CGSize(width: node.baseWidth, height: node.screenHeight)
            node.setSize(size)
            node.rootView.backgroundColor = .clear

            node.screenWrap.backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.06, alpha: 1)
            node.rootView.addSubview(node.screenWrap)
            node.installSurfaceLayers()

            // Soft neon glow: white, or the picture's own colour with Ambilight
            node.rootView.layer.shadowColor = UIColor.white.cgColor
            node.rootView.layer.shadowRadius = 22
            node.rootView.layer.shadowOffset = .zero

            node.dragPill.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            node.dragPill.layer.cornerRadius = 4
            node.dragPill.layer.shadowColor = UIColor.systemCyan.cgColor // wall-snap glow, off until snapped
            node.dragPill.layer.shadowRadius = 10
            node.dragPill.layer.shadowOpacity = 0
            node.dragPill.layer.shadowOffset = .zero
            node.rootView.addSubview(node.dragPill)

            // Hit area around drag pill for smooth dragging
            node.dragHandle.accessibilityIdentifier = model.id.uuidString
            node.dragHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleDragPill(_:))))
            node.dragHandle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handlePillHover(_:))))
            node.rootView.addSubview(node.dragHandle)

            // Resize arc outside the bottom-right corner
            node.resizeHandle.accessibilityIdentifier = model.id.uuidString
            node.resizeHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:))))
            node.resizeHandle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleResizeHover(_:))))
            node.rootView.addSubview(node.resizeHandle)

            // Tilt strips just outside the left/right edges; the thin line inside shows only while used or hovered
            for strip in node.tiltStrips {
                strip.accessibilityIdentifier = model.id.uuidString
                strip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleTilt(_:))))
                strip.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleTiltHover(_:))))
                let line = UIView()
                line.backgroundColor = .systemCyan
                line.layer.cornerRadius = 2.5
                line.alpha = 0
                line.isUserInteractionEnabled = false
                strip.addSubview(line)
                node.rootView.addSubview(strip)
            }

            // Gear on the primary window, Home on the others, in the same spot; syncFromState shows the right one.
            let rotateIcon = UIImage(systemName: "rectangle.portrait.rotate") ?? UIImage(systemName: "rotate.right")
            for (btn, icon, label) in [(node.closeBtn, UIImage(systemName: "xmark"), "Close"),
                                       (node.gearBtn, UIImage(systemName: "gearshape.fill"), "Home and Settings"),
                                       (node.homeBtn, UIImage(systemName: "house.fill"), "Make main window"),
                                       (node.rotateBtn, rotateIcon, "Landscape or portrait")] {
                btn.setImage(icon, for: .normal)
                btn.accessibilityLabel = label
                btn.tintColor = .white
                btn.backgroundColor = UIColor.white.withAlphaComponent(0.20)
                btn.layer.cornerRadius = 16
                btn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleBtnHover(_:))))
                node.rootView.addSubview(btn)
            }
            node.closeBtn.addAction(UIAction { [weak self] _ in self?.appState.closeWindow(model.id) }, for: .touchUpInside)
            node.gearBtn.addAction(UIAction { [weak self] _ in self?.toggleHome() }, for: .touchUpInside)
            node.homeBtn.addAction(UIAction { [weak self] _ in self?.appState.promoteToPrimary(model.id) }, for: .touchUpInside)
            node.rotateBtn.addAction(UIAction { [weak self, weak node] _ in if let node = node { self?.turn(node) } }, for: .touchUpInside)

            node.layout(size, cornerRadius: node.cornerRadius)
            node.applyCurve(appState.screenCurve, keyboardFrame: nil)

            switch model.kind {
            case .web(let urlStr, let isPortrait):
                let wv = makeWebView(frame: node.screenWrap.bounds, isPortrait: isPortrait)
                if let url = URL(string: urlStr) { wv.load(URLRequest(url: url)) }
                node.webView = wv
                node.micObserver = wv.observe(\.microphoneCaptureState) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.updateAudioSession() }
                }
                node.screenWrap.addSubview(wv)

            case .gallery:
                let host = UIHostingController(rootView: AnyView(SpatialGalleryView().environmentObject(appState)))
                host.view.frame = node.screenWrap.bounds
                host.view.backgroundColor = .clear
                node.galleryHost = host
                node.screenWrap.addSubview(host.view)

            case .pcStream(let host, let port, let token):
                let v = PCStreamView(frame: node.screenWrap.bounds, host: host, port: port, token: token)
                node.pcView = v
                node.screenWrap.addSubview(v)

            case .localMedia(let assetId, let isVideo, _):
                let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
                if let asset = fetch.firstObject {
                    if isVideo {
                        let opts = PHVideoRequestOptions()
                        opts.isNetworkAccessAllowed = true
                        node.photoRequest = PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { [weak self, weak node] avAsset, _, _ in
                            guard let avAsset = avAsset else { return }
                            let sound = avAsset.tracks(withMediaType: .audio).first
                            DispatchQueue.main.async {
                                // Closed while loading: don't start a player nobody can stop.
                                guard let self = self, let node = node, self.nodes[node.model.id] === node else { return }
                                let item = AVPlayerItem(asset: avAsset)
                                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferWidthKey as String: 32,
                                    kCVPixelBufferHeightKey as String: 18
                                ])
                                item.add(output)
                                node.videoOutput = output
                                node.voice = sound.flatMap { SpatialVoice.install(on: item, track: $0) }
                                let player = AVPlayer(playerItem: item)
                                let layer = AVPlayerLayer(player: player)
                                layer.videoGravity = .resizeAspectFill
                                layer.frame = node.screenWrap.bounds
                                node.screenWrap.layer.addSublayer(layer)
                                node.player = player
                                player.play()
                            }
                        }
                    } else {
                        let iv = UIImageView(frame: node.screenWrap.bounds)
                        iv.contentMode = .scaleAspectFill
                        iv.clipsToBounds = true
                        node.screenWrap.addSubview(iv)

                        let opts = PHImageRequestOptions()
                        opts.isNetworkAccessAllowed = true
                        opts.deliveryMode = .highQualityFormat
                        node.photoRequest = PHImageManager.default().requestImage(
                            for: asset,
                            targetSize: CGSize(width: 1440, height: 1440),
                            contentMode: .aspectFill,
                            options: opts
                        ) { [weak iv, weak node] img, _ in
                            let light = img?.cgImage.flatMap { EdgeLight.color(of: $0) }
                            DispatchQueue.main.async {
                                iv?.image = img
                                if let light = light { node?.lightGoal = light }
                            }
                        }
                    }
                }
            }

            node.rotateBtn.isHidden = node.turnableContent == nil
            placeNodeInFront(node)
            return node
        }

        // MARK: - Landscape / portrait
        /// Morphs the window between 16:9 and 9:16 around its own centre; the page re-flows once, under a short blur.
        private func turn(_ node: SpatialWindowNode) {
            guard let content = node.turnableContent, !node.isMorphing else { return }
            node.isMorphing = true
            let old = CGSize(width: node.baseWidth, height: node.screenHeight)
            let new = old.width > old.height ? SpatialWindowNode.portrait : SpatialWindowNode.landscape

            let cover = UIVisualEffectView(effect: nil)
            cover.frame = node.screenWrap.bounds
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.isUserInteractionEnabled = false
            node.screenWrap.addSubview(cover)

            // The 3D surface takes the new size at once, at the same points per metre; the old shape is laid out centred
            // on it, so nothing moves on screen until the spring starts.
            UIView.performWithoutAnimation {
                let radius = node.cornerRadius
                node.setPlainLook()
                node.physicalWidth *= Float(new.width / old.width)
                node.setSize(new)
                node.layout(old, at: CGPoint(x: (new.width - old.width) * 0.5, y: (new.height - old.height) * 0.5), cornerRadius: radius)
            }
            node.invalidate()
            updateWindows()

            let blurIn = UIViewPropertyAnimator(duration: 0.16, curve: .easeOut) { cover.effect = UIBlurEffect(style: .regular) }
            blurIn.addCompletion { _ in
                content.frame = CGRect(origin: .zero, size: new)
                let blurOut = UIViewPropertyAnimator(duration: 0.3, curve: .easeInOut) { cover.effect = nil }
                blurOut.addCompletion { _ in cover.removeFromSuperview() }
                blurOut.startAnimation(afterDelay: 0.3)
            }
            blurIn.startAnimation()

            let morph = UIViewPropertyAnimator(duration: 0.6, dampingRatio: 0.82) {
                node.layout(new, cornerRadius: node.cornerRadius)
                if self.keyboard.superview === node.rootView { self.placeKeyboard() }
            }
            morph.addCompletion { [weak self] _ in
                node.isMorphing = false
                guard let self = self else { return }
                node.applyCurve(self.appState.screenCurve, keyboardFrame: self.keyboardFrame(on: node))
            }
            morph.startAnimation()
        }

        // MARK: - Gestures (Drag, Resize, Tilt, Bluetooth Mouse Hover)
        private func windowNode(for gr: UIGestureRecognizer) -> SpatialWindowNode? {
            gr.view?.accessibilityIdentifier.flatMap(UUID.init(uuidString:)).flatMap { nodes[$0] }
        }

        private func windowNode(showing webView: WKWebView?) -> SpatialWindowNode? {
            nodes.values.first(where: { $0.webView != nil && $0.webView === webView })
        }

        /// Assigning a @Published value re-syncs the whole scene, so only do it on a real change.
        private func activate(_ node: SpatialWindowNode) {
            if appState.activeWindowId != node.model.id { appState.activeWindowId = node.model.id }
        }

        private func isHovering(_ gr: UIGestureRecognizer) -> Bool { gr.state == .began || gr.state == .changed }

        private func screenCenter(of node: SpatialWindowNode) -> CGPoint {
            node.screenWrap.convert(CGPoint(x: node.baseWidth * 0.5, y: node.screenHeight * 0.5), to: leftStage)
        }

        private func cameraPosition() -> SIMD3<Float>? {
            arView.session.currentFrame.map {
                let t = $0.camera.transform.columns.3
                return SIMD3<Float>(t.x, t.y, t.z)
            }
        }

        /// Yaw that makes a window at `pos` face `viewer`.
        private func facingYaw(at pos: SIMD3<Float>, viewer: SIMD3<Float>) -> Float {
            atan2(viewer.x - pos.x, viewer.z - pos.z)
        }

        /// Limits how far a window may turn away, so it is never dragged edge-on or seen from behind.
        private func clampTilt(_ yaw: Float, facing: Float) -> Float {
            facing + max(-1.05, min(1.05, SurfaceBasis.wrap(yaw - facing)))
        }

        @objc private func handleDragPill(_ gr: UIPanGestureRecognizer) {
            guard let node = windowNode(for: gr) else { return }
            let delta = gr.translation(in: leftStage)
            gr.setTranslation(.zero, in: leftStage)
            activate(node)

            if appState.envMode == .black {
                node.blackOffset.x += delta.x
                node.blackOffset.y += delta.y
                return
            }

            switch gr.state {
            case .began:
                letGo(node)
                node.isHeld = true
                let distance = cameraPosition().map { simd_distance($0, node.worldPos) } ?? 1.65
                if node.isWallSnapped {
                    // Keep holding on to the wall even if you've stepped back since it was hung.
                    node.freeDistance = max(node.freeDistance, distance - 0.9)
                } else {
                    node.freeDistance = max(0.5, min(6, distance))
                    node.freeYaw = node.yaw
                    node.freePitch = node.pitch
                }
                let c = screenCenter(of: node)
                drag = (node.model.id, CGPoint(x: c.x + delta.x, y: c.y + delta.y))
                wall = nil
                lastWallProbe = 0
                updatePillGlow(node, dragging: true)
            case .changed:
                drag?.point.x += delta.x
                drag?.point.y += delta.y
            default:
                drag = nil
                node.isHeld = false
                updatePillGlow(node, dragging: false)
            }
        }

        // MARK: - Anchoring
        /// Takes the window off its anchor, to be moved by hand.
        private func letGo(_ node: SpatialWindowNode) {
            if let anc = node.anchor { arView.session.remove(anchor: anc) }
            node.anchor = nil
            node.anchorPose = nil
        }

        /// Hangs every resting window on an ARAnchor at its exact place, and picks up ARKit's corrections to the ones it has.
        private func followAnchors(_ frame: ARFrame, now: TimeInterval) {
            guard now - lastAnchorCheck > 0.1, case .normal = frame.camera.trackingState else { return }
            lastAnchorCheck = now
            for node in nodes.values where node.anchor == nil && node.goal == nil && !node.isHeld {
                let c = cos(node.yaw), s = sin(node.yaw)
                let m = simd_float4x4(SIMD4<Float>(c, 0, -s, 0), SIMD4<Float>(0, 1, 0, 0), SIMD4<Float>(s, 0, c, 0),
                                      SIMD4<Float>(node.worldPos.x, node.worldPos.y, node.worldPos.z, 1))
                let anc = ARAnchor(name: node.model.id.uuidString, transform: m)
                node.anchor = anc
                arView.session.add(anchor: anc)
            }
            for anc in frame.anchors { // planes and room mesh have no name
                guard let id = anc.name.flatMap(UUID.init(uuidString:)), let node = nodes[id],
                      node.anchor?.identifier == anc.identifier else { continue }
                let m = anc.transform
                node.anchorPose = (SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z), atan2(m.columns.2.x, m.columns.2.z))
            }
        }

        /// Once per frame while a pill is held: the window follows the finger (and the phone), or hangs on the wall behind it.
        private func updateDrag(_ view: CameraView, now: TimeInterval) {
            guard let d = drag, let node = nodes[d.id] else { return }
            let dir = view.direction(through: d.point)
            if now - lastWallProbe > 1.0 / 15.0 {
                lastWallProbe = now
                wall = findWall(from: view.origin, direction: dir)
            }

            // Sticks when the wall is within 0.9 m behind the window, lets go past 1.2 m, so it can't flicker at the limit.
            let limit: Float = node.freeDistance + (node.isWallSnapped ? 1.2 : 0.9)
            var goal: SpatialWindowNode.Goal?
            if let w = wall {
                let facing = simd_dot(w.normal, dir)
                if facing < -0.15 {
                    let t = simd_dot(w.normal, w.point - view.origin) / facing
                    if t > 0.3 && t < limit {
                        // 3 cm off the surface, flat against it, like a mounted TV
                        let gap: Float = 0.03
                        let onWall: SIMD3<Float> = view.origin + dir * t
                        goal = SpatialWindowNode.Goal(pos: onWall + w.normal * gap, yaw: atan2(w.normal.x, w.normal.z), pitch: 0)
                    }
                }
            }

            if (goal != nil) != node.isWallSnapped {
                node.isWallSnapped = (goal != nil)
                node.easeUntil = now + 0.35
                updatePillGlow(node, dragging: true)
            }
            if goal == nil {
                let pos = view.origin + dir * node.freeDistance
                let yaw = clampTilt(node.freeYaw, facing: facingYaw(at: pos, viewer: view.origin))
                goal = SpatialWindowNode.Goal(pos: pos, yaw: yaw, pitch: node.freePitch)
            }
            node.goal = goal
        }

        private func findWall(from origin: SIMD3<Float>, direction: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>)? {
            func cast(_ target: ARRaycastQuery.Target) -> ARRaycastResult? {
                arView.session.raycast(ARRaycastQuery(origin: origin, direction: direction, allowing: target, alignment: .vertical)).first
            }
            guard let hit = cast(.existingPlaneGeometry) ?? cast(.estimatedPlane) else { return nil }
            let m = hit.worldTransform
            var n = SIMD3<Float>(m.columns.1.x, 0, m.columns.1.z) // a plane's Y axis is its normal; walls are plumb
            guard simd_length(n) > 0.1 else { return nil }
            n = simd_normalize(n)
            if simd_dot(n, direction) > 0 { n = -n }
            return (SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z), n)
        }

        /// White normally; cyan and pulsing while held on a wall; a still, soft glow once left there.
        private func updatePillGlow(_ node: SpatialWindowNode, dragging: Bool) {
            let pulsing = node.isWallSnapped && dragging
            UIView.animate(withDuration: 0.15) {
                node.dragPill.backgroundColor = pulsing ? UIColor.systemCyan : UIColor.white.withAlphaComponent(0.75)
            }
            let glow = node.dragPill.layer
            glow.shadowOpacity = node.isWallSnapped ? 0.55 : 0
            glow.removeAnimation(forKey: "snap")
            if pulsing {
                let pulse = CABasicAnimation(keyPath: "shadowOpacity")
                pulse.fromValue = 0.35
                pulse.toValue = 1.0
                pulse.duration = 0.5
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                glow.add(pulse, forKey: "snap")
            }
        }

        @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
            guard let node = windowNode(for: gr), let handle = gr.view as? CornerResizeHandle else { return }
            let finger = gr.location(in: leftStage)
            let c = screenCenter(of: node)
            let distance = max(20, hypot(finger.x - c.x, finger.y - c.y))
            switch gr.state {
            case .began:
                activate(node)
                handle.setActive(true)
                resizeStart = (node.userScale, distance)
            case .changed:
                node.userScale = max(0.50, min(2.20, resizeStart.scale * distance / resizeStart.distance))
            default:
                handle.setActive(false)
            }
        }

        @objc private func handleResizeHover(_ gr: UIHoverGestureRecognizer) {
            (gr.view as? CornerResizeHandle)?.setActive(isHovering(gr))
        }

        /// Sideways turns the window (the grabbed edge follows the finger), up/down tips it slightly.
        @objc private func handleTilt(_ gr: UIPanGestureRecognizer) {
            guard let node = windowNode(for: gr) else { return }
            let delta = gr.translation(in: leftStage)
            gr.setTranslation(.zero, in: leftStage)
            switch gr.state {
            case .began:
                activate(node)
                letGo(node)
                node.isHeld = true
                tiltsPitch = abs(delta.y) > abs(delta.x)
                showTiltLine(gr.view, true)
            case .changed:
                break
            default:
                node.isHeld = false
                showTiltLine(gr.view, false)
                return
            }

            let turn: Float = tiltsPitch ? 0 : -Float(delta.x) * 0.006
            let tip: Float = tiltsPitch ? -Float(delta.y) * 0.003 : 0
            if appState.envMode == .black {
                node.blackYaw = max(-1.05, min(1.05, node.blackYaw + turn))
                node.blackPitch = max(-0.3, min(0.3, node.blackPitch + tip))
            } else {
                let viewer = cameraPosition() ?? .zero
                node.goal = nil
                node.yaw = clampTilt(node.yaw + turn, facing: facingYaw(at: node.worldPos, viewer: viewer))
                node.pitch = max(-0.3, min(0.3, node.pitch + tip))
                if node.isWallSnapped {
                    node.isWallSnapped = false
                    updatePillGlow(node, dragging: false)
                }
            }
        }

        @objc private func handleTiltHover(_ gr: UIHoverGestureRecognizer) { showTiltLine(gr.view, isHovering(gr)) }

        private func showTiltLine(_ strip: UIView?, _ on: Bool) {
            UIView.animate(withDuration: 0.15) { strip?.subviews.first?.alpha = on ? 0.9 : 0 }
        }

        @objc private func handlePillHover(_ gr: UIHoverGestureRecognizer) {
            guard let node = windowNode(for: gr), drag == nil else { return }
            let on = isHovering(gr)
            UIView.animate(withDuration: 0.12) {
                node.dragPill.backgroundColor = on ? UIColor.systemCyan : UIColor.white.withAlphaComponent(0.75)
            }
        }

        @objc private func handleBtnHover(_ gr: UIHoverGestureRecognizer) {
            guard let v = gr.view else { return }
            UIView.animate(withDuration: 0.12) {
                v.transform = (gr.state == .began || gr.state == .changed) ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
            }
        }

        private func makeWebView(frame: CGRect, isPortrait: Bool) -> WKWebView {
            let cfg = WKWebViewConfiguration()
            cfg.allowsInlineMediaPlayback = true
            cfg.mediaTypesRequiringUserActionForPlayback = []
            cfg.preferences.isElementFullscreenEnabled = false
            cfg.userContentController.addUserScript(WKUserScript(source: fullscreenShimJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            cfg.userContentController.addUserScript(WKUserScript(source: injectedJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
            cfg.userContentController.addUserScript(WKUserScript(source: webSpatialJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            cfg.userContentController.add(self, name: "spatialAudio")
            cfg.userContentController.add(self, name: "spatialFS")
            cfg.userContentController.add(self, name: "spatialKeyboard")

            let wv = WKWebView(frame: frame, configuration: cfg)
            wv.navigationDelegate = self
            wv.uiDelegate = self
            wv.isOpaque = false
            wv.backgroundColor = .black
            wv.scrollView.backgroundColor = .black
            if isPortrait {
                wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            }
            return wv
        }

        private func placeNodeInFront(_ node: SpatialWindowNode) {
            letGo(node) // followAnchors hangs it again at the new place
            node.blackOffset = .zero
            node.blackYaw = 0
            node.blackPitch = 0
            node.yaw = 0
            node.pitch = 0
            node.goal = nil
            node.isHeld = false
            node.freeDistance = 1.65
            node.isWallSnapped = false
            updatePillGlow(node, dragging: false)
            node.invalidate()
            if let cam = arView.session.currentFrame?.camera.transform {
                let forward = -simd_normalize(SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z))
                let origin = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
                // visionOS-style upright window: world-up + yaw only, ignores phone roll/orientation.
                let flat = SIMD3<Float>(forward.x, 0, forward.z)
                node.yaw = simd_length(flat) > 0.1 ? atan2(-flat.x, -flat.z) : 0
                let offset = node.model.isPrimary ? SIMD3<Float>(0, 0, 0) : (node.basis.right * 0.42 + SIMD3<Float>(0, 0.05, 0))
                node.worldPos = origin + forward * 1.65 + offset
            } else {
                node.worldPos = SIMD3<Float>(0, 0, -1.65)
            }
        }

        private func recenterAll() {
            headTracker.recenter()
            drag = nil
            nodes.values.forEach { placeNodeInFront($0) }
            if homeShown { placeNodeInFront(homeNode) }
        }

        // MARK: - PC Share QR scan
        private func startPCScan() {
            appState.showHome = false
            if appState.envMode == .black {
                envBeforeScan = .black
                appState.envMode = .ar // camera must run to see the QR
            }
            syncFromState()
            isScanningQR = true
            arView.session.delegate = self // 60 frame callbacks a second, so only while scanning
            leftStage.isHidden = true
            scanOverlay.isHidden = false
        }

        @objc private func cancelPCScan() {
            guard isScanningQR else { return }
            isScanningQR = false
            arView.session.delegate = nil
            leftStage.isHidden = false
            scanOverlay.isHidden = true
            if let env = envBeforeScan {
                envBeforeScan = nil
                appState.envMode = env
                syncFromState()
            }
        }

        /// Accepts only sppc://<host>:<port>?k=<alnum token> from the DeepIn PC app; any other QR is ignored.
        private func handleScannedQR(_ payload: String) -> Bool {
            guard let c = URLComponents(string: payload), c.scheme == "sppc",
                  let host = c.host, !host.isEmpty,
                  let port = c.port, (1...65535).contains(port),
                  let token = c.queryItems?.first(where: { $0.name == "k" })?.value,
                  (1...63).contains(token.count),
                  token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
            else { return false }
            cancelPCScan()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            appState.openPCStream(host: host, port: UInt16(port), token: token)
            return true
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard isScanningQR, !qrBusy else { return }
            qrFrameCount &+= 1
            guard qrFrameCount % 6 == 0 else { return } // ~10 scans/s is plenty
            qrBusy = true
            let pixels = frame.capturedImage // keep the buffer only, never the ARFrame
            qrQueue.async { [weak self] in
                let req = VNDetectBarcodesRequest()
                req.symbologies = [.qr]
                try? VNImageRequestHandler(cvPixelBuffer: pixels, options: [:]).perform([req])
                let payloads = (req.results ?? []).compactMap { $0.payloadStringValue }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.qrBusy = false
                    guard self.isScanningQR else { return }
                    for p in payloads {
                        if self.handleScannedQR(p) { break }
                    }
                }
            }
        }

        // MARK: - Home
        private func toggleHome() {
            appState.showHome.toggle()
            syncFromState()
        }

        private func closeHome() {
            appState.showHome = false
            syncFromState()
        }

        private func syncSettings() {
            let pc = nodes.values.first(where: { $0.pcView != nil })?.pcView
            home.settings.sync(from: appState, pcStatus: pc?.statusText)
        }

        /// Blurry fade: what leaves melts into a blur, then what arrives comes out of it. Windows only go transparent,
        /// they are never hidden or paused, so video and sound keep running behind Home.
        private func updateHomeVisibility() {
            let open = appState.showHome
            guard open != homeShown else { return }
            homeShown = open
            if appState.keyboardVisible { appState.keyboardVisible = false }
            if open {
                placeNodeInFront(homeNode)
                // Black mode: in front of where you look now, not where you last recentred.
                homeNode.blackOffset = CGPoint(x: CGFloat(headTracker.deltaYaw) * leftStage.bounds.width * 1.15,
                                               y: -CGFloat(headTracker.deltaPitch) * leftStage.bounds.height * 1.15)
                home.show(.apps)
                homeStage.isHidden = false
                cursorWinPt = CGPoint(x: HomePanelView.size.width * 0.5, y: HomePanelView.size.height * 0.5)
            } else {
                home.endEditing(true)
            }
            leftStage.isUserInteractionEnabled = !open
            homeStage.isUserInteractionEnabled = open
            veil.isHidden = false

            if homeAnimator?.state == .active { homeAnimator?.stopAnimation(true) } // toggled again mid-fade: carry on from what is on screen
            let leave = UIViewPropertyAnimator(duration: 0.22, curve: .easeIn) {
                self.veil.effect = UIBlurEffect(style: .regular)
                if open { self.leftStage.alpha = 0 } else { self.setHomeVisible(false) }
            }
            leave.addCompletion { [weak self] _ in
                guard let self = self else { return }
                let arrive = UIViewPropertyAnimator(duration: 0.32, curve: .easeOut) {
                    self.veil.effect = nil
                    if open { self.setHomeVisible(true) } else { self.leftStage.alpha = 1 }
                }
                arrive.addCompletion { [weak self] _ in
                    self?.veil.isHidden = true
                    self?.homeStage.isHidden = !open
                }
                self.homeAnimator = arrive
                arrive.startAnimation()
            }
            homeAnimator = leave
            leave.startAnimation()
        }

        private func setHomeVisible(_ on: Bool) {
            home.setShown(on)
            backBtn.alpha = on ? 1 : 0
        }

        private func toggleKeyboard() {
            if homeShown { return } // Home shows it by itself when a shortcut is being typed
            appState.keyboardVisible.toggle()
            updateKeyboardVisibility()
        }

        private func updateKeyboardVisibility() {
            let kb = keyboard
            let show = appState.keyboardVisible
            if show { placeKeyboard() }
            if show && kb.isHidden {
                kb.isHidden = false
                kb.alpha = 0
                refreshShadows()
                UIView.animate(withDuration: 0.22) { kb.alpha = 1 }
            } else if !show && !kb.isHidden {
                UIView.animate(withDuration: 0.18, animations: { kb.alpha = 0 }) { [weak self] _ in
                    guard let self = self, !self.appState.keyboardVisible else { return } // opened again meanwhile
                    kb.isHidden = true
                    self.refreshShadows()
                }
            }
        }

        private func handleHomeAction(_ action: String) {
            switch action {
            case "youtube":
                openSite("https://www.youtube.com", title: "YouTube") { $0.hasSuffix("youtube.com") && $0 != "music.youtube.com" }
            case "youtube_music": openSite("https://music.youtube.com", title: "YouTube Music") { $0 == "music.youtube.com" }
            case "gemini": appState.openWeb("https://gemini.google.com", title: "Gemini")
            case "instagram": appState.openWeb("https://www.instagram.com", title: "Instagram", isPortrait: true)
            case "web": appState.openWeb("https://duckduckgo.com", title: "Web")
            case "gallery": appState.openGallery()
            case "pc_share": startPCScan()
            case "toggle_env": appState.envMode = (appState.envMode == .ar) ? .black : .ar
            case "toggle_vr": appState.isVRMode.toggle()
            case "ambilight": appState.ambilight.toggle()
            case "spatial_audio": appState.spatialAudio.toggle()
            case "mix_audio": appState.mixWebAudio.toggle()
            case "stabilization":
                appState.stabilization.toggle()
                nodes.values.forEach { $0.invalidate() }
            case "microphone":
                appState.webMicrophone.toggle()
                if !appState.webMicrophone { nodes.values.forEach { $0.webView?.setMicrophoneCaptureState(.none, completionHandler: nil) } }
            case "tilt":
                appState.tiltEnabled.toggle()
                if !appState.tiltEnabled {
                    for node in nodes.values {
                        node.blackYaw = 0
                        node.blackPitch = 0
                        node.pitch = 0
                    }
                }
            case "keyboard":
                closeHome()
                toggleKeyboard()
            case "recenter": recenterAll()
            default: break
            }
            syncFromState()
        }

        /// Goes to the window already on that site; otherwise opens a new one rather than replace what's playing.
        private func openSite(_ url: String, title: String, isHost: (String) -> Bool) {
            if let n = nodes.values.first(where: { $0.webView?.url?.host.map(isHost) == true }) {
                appState.focus(n.model.id)
            } else {
                appState.openWeb(url, title: title)
            }
        }

        // MARK: - Microphone for web pages
        // The selector is spelled out: if a future SDK changes the Swift signature, WebKit still finds this method.
        @objc(webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:)
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
            guard type == .microphone else { decisionHandler(.prompt); return } // camera: WebKit asks, as before
            guard appState.webMicrophone else { decisionHandler(.deny); return }
            AVAudioSession.sharedInstance().requestRecordPermission { [weak self, weak webView] allowed in
                DispatchQueue.main.async {
                    guard allowed, let self = self, let webView = webView else { decisionHandler(.deny); return }
                    self.micAskedAt = CACurrentMediaTime()
                    self.updateAudioSession()
                    if let node = self.windowNode(showing: webView) { self.sendEar(node, node.lastEar) } // out of "mix" before it records
                    // The window's own page is trusted once the toggle and iOS allow it; a frame inside it still has to ask.
                    decisionHandler(frame.isMainFrame ? .grant : .prompt)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.updateAudioSession() }
                }
            }
        }

        private var isMicWanted: Bool {
            CACurrentMediaTime() - micAskedAt < 5 || nodes.values.contains { $0.webView.map { $0.microphoneCaptureState != .none } ?? false }
        }

        /// Recording session while a page uses the microphone, back to mixable playback as soon as none does.
        private func updateAudioSession() {
            let wanted = isMicWanted
            guard wanted != isMicSession else { return }
            isMicSession = wanted
            AppAudio.configure(recording: wanted)
        }

        // MARK: - 8D sound
        private func placeSound(of node: SpatialWindowNode, at ear: SIMD3<Float>, now: TimeInterval) {
            if let voice = node.voice { spatialAudio.update(voice, at: ear, on: appState.spatialAudio, now: now) }
            guard node.webView != nil else { return }
            // 20 times a second while a page plays through it, and a slow heartbeat so new pages learn the settings.
            let since = now - node.lastEarSent
            guard since > 1 || (node.webIsRouted && since > 0.05 && simd_distance(ear, node.lastEar) > 0.02) else { return }
            node.lastEarSent = now
            sendEar(node, ear)
        }

        private func sendEar(_ node: SpatialWindowNode, _ ear: SIMD3<Float>) {
            node.lastEar = ear
            let js = String(format: "window.__spPlace && __spPlace(%.3f,%.3f,%.3f,%@,%@)", ear.x, ear.y, ear.z,
                            appState.spatialAudio ? "true" : "false", appState.mixWebAudio && !isMicWanted ? "true" : "false")
            node.webView?.evaluateJavaScript(js, completionHandler: nil)
        }

        // MARK: - Ambilight
        /// About 3 tiny samples a second per window, the next one only after the last has arrived.
        private func sampleLight(of node: SpatialWindowNode, now: TimeInterval) {
            guard now >= node.nextLightSample else { return }
            node.nextLightSample = now + 0.33
            if let wv = node.webView {
                node.nextLightSample = now + 3 // in case the page never answers
                let cfg = WKSnapshotConfiguration()
                cfg.snapshotWidth = 16
                cfg.afterScreenUpdates = false
                wv.takeSnapshot(with: cfg) { [weak node] image, _ in
                    guard let node = node else { return }
                    node.nextLightSample = CACurrentMediaTime() + 0.33
                    if let c = image?.cgImage.flatMap({ EdgeLight.color(of: $0) }) { node.lightGoal = c }
                }
            } else if let output = node.videoOutput, let player = node.player {
                if let frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil),
                   let c = EdgeLight.color(of: frame) { node.lightGoal = c }
            } else if let frame = node.pcView?.currentFrame(), let c = EdgeLight.color(of: frame) {
                node.lightGoal = c
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "spatialFS", let state = message.body as? String {
                // Grow the window that actually went fullscreen (YouTube, Web, any page), not only the primary.
                windowNode(showing: message.webView)?.isVideoFullscreenExpanded = (state == "enter")
            } else if message.name == "spatialAudio" {
                windowNode(showing: message.webView)?.webIsRouted = true
            } else if message.name == "spatialKeyboard", let dict = message.body as? [String: Any] {
                guard !homeShown else { return } // a page behind Home must not take the keyboard
                if let n = windowNode(showing: message.webView) { activate(n) } // type into the window that asked
                if let val = dict["value"] as? String { keyboard.setPreviewText(val) }
                appState.keyboardVisible = true
                updateKeyboardVisibility()
            }
        }

        /// A new page starts windowed, even if the old one was left in fullscreen.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard let node = windowNode(showing: webView) else { return }
            node.isVideoFullscreenExpanded = false
            node.webIsRouted = false
        }

        private func activeWebNode() -> SpatialWindowNode? {
            if let aid = appState.activeWindowId, let n = nodes[aid], n.webView != nil { return n }
            return nodes.values.first(where: { $0.model.isPrimary && $0.webView != nil })
        }

        private func sendTextToActiveWeb(_ ch: String) {
            guard let wv = activeWebNode()?.webView else { return }
            let esc = ch.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            wv.evaluateJavaScript("window.__spType && window.__spType('\(esc)');", completionHandler: nil)
        }

        private func sendBackspaceToActiveWeb() {
            activeWebNode()?.webView?.evaluateJavaScript("window.__spBackspace && window.__spBackspace();", completionHandler: nil)
        }

        private func sendSubmitToActiveWeb() {
            activeWebNode()?.webView?.evaluateJavaScript("window.__spSubmit && window.__spSubmit();", completionHandler: nil)
        }

        private func setupGameController() {
            NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
                guard let self = self, let c = n.object as? GCController else { return }
                self.ps4Controller = c
                self.appState.ps4Connected = true
                self.cursorDot.isHidden = false
                self.syncSettings()
            }
            NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.ps4Controller = nil
                self.appState.ps4Connected = false
                self.cursorDot.isHidden = true
            }
            if let existing = GCController.controllers().first {
                ps4Controller = existing
                appState.ps4Connected = true
                cursorDot.isHidden = false
            }
        }

        private func pollPS4() {
            guard let pad = ps4Controller?.extendedGamepad else { return }
            // The cursor goes where the action is: Home, then the window with the keyboard, then the active window.
            let wanted = homeShown ? homeNode : (appState.keyboardVisible ? keyboardNode : appState.activeWindowId.flatMap { nodes[$0] })
            guard let active = wanted ?? primaryNode else { return }

            let reach = cursorBounds(on: active)
            let lx = CGFloat(pad.leftThumbstick.xAxis.value)
            let ly = CGFloat(pad.leftThumbstick.yAxis.value)
            if abs(lx) > 0.12 || abs(ly) > 0.12 {
                cursorWinPt.x += lx * 14.0
                cursorWinPt.y -= ly * 14.0
            }
            cursorWinPt.x = max(reach.minX, min(reach.maxX, cursorWinPt.x))
            cursorWinPt.y = max(reach.minY, min(reach.maxY, cursorWinPt.y))

            let ry = CGFloat(pad.rightThumbstick.yAxis.value)
            if abs(ry) > 0.18, homeShown {
                home.scrollGrid(by: -ry * 14)
            } else if abs(ry) > 0.18, let wv = active.webView {
                wv.evaluateJavaScript("window.scrollBy(0, \(Int(-ry * 22)));", completionHandler: nil)
            }

            let now = CACurrentMediaTime()
            if now - lastButtonTime > 0.24 {
                if pad.buttonY.isPressed {
                    lastButtonTime = now
                    toggleHome()
                } else if pad.buttonX.isPressed {
                    lastButtonTime = now
                    toggleKeyboard()
                } else if pad.buttonMenu.isPressed {
                    lastButtonTime = now
                    recenterAll()
                } else if pad.buttonB.isPressed {
                    lastButtonTime = now
                    if isScanningQR { cancelPCScan() }
                    else if homeShown, home.page == .addShortcut { home.show(.apps) }
                    else if homeShown { closeHome() }
                    else if appState.keyboardVisible { appState.keyboardVisible = false; syncFromState() }
                    else if active.isVideoFullscreenExpanded { active.webView?.evaluateJavaScript("document.exitFullscreen()", completionHandler: nil) }
                    else { active.webView?.goBack() }
                } else if pad.buttonA.isPressed {
                    lastButtonTime = now
                    performPS4Click(on: active)
                }
            }

            let ptInLeft = active.rootView.layer.convert(cursorWinPt, to: leftEye.layer)
            guard abs(ptInLeft.x - cursorDot.center.x) > 0.05 || abs(ptInLeft.y - cursorDot.center.y) > 0.05 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorDot.center = ptInLeft
            CATransaction.commit()
        }

        /// Everything the PS4 cursor may reach, in the window's own coordinates.
        private func cursorBounds(on node: SpatialWindowNode) -> CGRect {
            if node === homeNode { return CGRect(origin: .zero, size: HomePanelView.size).union(backBtn.frame) }
            let area = CGRect(x: 0, y: 0, width: node.baseWidth, height: node.screenHeight + 56).union(node.rotateBtn.frame)
            return keyboardFrame(on: node).map { area.union($0) } ?? area
        }

        private func performPS4Click(on node: SpatialWindowNode) {
            let pt = cursorWinPt
            if let wv = node.webView, node.screenWrap.frame.contains(pt) {
                let js = "var el=document.elementFromPoint(\(pt.x),\(pt.y)); if(el){ el.focus && el.focus(); el.click(); }"
                wv.evaluateJavaScript(js, completionHandler: nil)
                return
            }
            // The round buttons are small for a stick-driven cursor, so near them counts too.
            if node !== homeNode {
                for btn in [node.closeBtn, node.gearBtn, node.homeBtn, node.rotateBtn]
                where !btn.isHidden && btn.frame.insetBy(dx: -4, dy: -8).contains(pt) {
                    btn.sendActions(for: .touchUpInside)
                    return
                }
            }
            pressControl(in: node.rootView, at: pt)
        }

        private func onTick() {
            guard containerView != nil else { return }
            layoutEyes() // no-op unless the screen actually changed (rotation)
            if !isScanningQR { updateWindows() } // windows are hidden while scanning
            pollPS4()
        }

        private func updateWindows() {
            let eye = leftStage.bounds.size
            guard eye.width > 1, eye.height > 1 else { return }
            let now = CACurrentMediaTime()
            let isBlack = (appState.envMode == .black)
            let orientation = containerView?.window?.windowScene?.interfaceOrientation ?? .landscapeRight
            var view: CameraView?
            var room: BlackRoom?
            var roll: Float = 0
            if isBlack {
                headTracker.update()
                room = BlackRoom(eye: eye, headYaw: headTracker.deltaYaw, headPitch: headTracker.deltaPitch)
                roll = headTracker.roll(orientation)
            } else if let frame = arView.session.currentFrame {
                let v = CameraView(camera: frame.camera, orientation: orientation, size: eye)
                // Back from Black mode with Home open: the old frame doesn't know where you look now, so wait for a new one.
                if homeAwaitsCamera, now - frame.timestamp < 0.2 {
                    homeAwaitsCamera = false
                    placeNodeInFront(homeNode)
                }
                updateDrag(v, now: now)
                followAnchors(frame, now: now)
                view = v
            }
            if homeShown, now - lastHomeSync > 1 { // the PC connection changes on its own
                lastHomeSync = now
                syncSettings()
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            for node in nodes.values {
                project(node, view: view, room: room, eye: eye, now: now)
                if let room = room {
                    let p = room.position(offset: node.blackOffset)
                    placeSound(of: node, at: room.earPosition(p, roll: roll), now: now)
                    updateLight(of: node, at: p, in: room, now: now)
                } else if let view = view {
                    placeSound(of: node, at: view.earPosition(node.worldPos), now: now)
                    node.light = SpatialWindowNode.white
                    node.showLight()
                }
            }
            if !homeStage.isHidden {
                project(homeNode, view: view, room: room, eye: eye, now: now)
            }

            CATransaction.commit()
        }

        /// Colours the glow around the window and its pool on the floor, and keeps the pool right under it.
        private func updateLight(of node: SpatialWindowNode, at p: SIMD3<Float>, in room: BlackRoom, now: TimeInterval) {
            if appState.ambilight && !homeShown { sampleLight(of: node, now: now) }
            let goal = appState.ambilight ? node.lightGoal : SpatialWindowNode.white
            node.light += (goal - node.light) * 0.06 // about a third of a second: no flicker on cuts
            node.showLight()
            let width = node.physicalWidth * Float(windowScale(node))
            let height = width * Float(node.screenHeight / node.baseWidth)
            leftGlowFloor.update(node.model.id, place: homeShown ? nil : room.pool(under: p, width: width, height: height), color: node.light)
        }

        private func windowScale(_ node: SpatialWindowNode) -> CGFloat {
            (appState.isVRMode ? appState.vrScale : 1.0) * node.userScale * node.expand
        }

        /// Puts a window (or Home) where it belongs on screen this frame.
        private func project(_ node: SpatialWindowNode, view: CameraView?, room: BlackRoom?, eye: CGSize, now: TimeInterval) {
            let expandTarget: CGFloat = node.isVideoFullscreenExpanded ? 1.48 : 1.0
            let expanding = abs(expandTarget - node.expand) > 0.002
            node.expand = expanding ? node.expand + (expandTarget - node.expand) * 0.22 : expandTarget
            let scale = windowScale(node)

            var quad: ScreenQuad
            if let room = room {
                let s = min(eye.width / 1180.0, eye.height / 720.0) * scale
                quad = node.blackQuad(center: room.center(offset: node.blackOffset), scale: s)
            } else {
                guard let view = view else { return }
                node.stepTowardGoal(now: now, held: drag?.id == node.model.id)
                node.stepTowardAnchor()
                let halfW = node.physicalWidth * 0.5 * Float(scale)
                let halfH = halfW * Float(node.screenHeight / max(node.baseWidth, 1))
                guard let q = view.project(center: node.worldPos, basis: node.basis, halfWidth: halfW, halfHeight: halfH) else {
                    if !node.rootView.isHidden { node.rootView.isHidden = true }
                    node.invalidate()
                    return
                }
                quad = q
            }
            if node.rootView.isHidden { node.rootView.isHidden = false }

            if appState.stabilization { quad = node.steady.filter(quad, at: now) }
            if let last = node.lastQuad, quad.maxDelta(to: last) < 0.05 { return } // unchanged: no homography, no layer write
            node.lastQuad = quad
            if let m = HomographySolver.computeTransform(width: node.baseWidth, height: node.screenHeight, quad: quad) {
                node.rootView.layer.transform = m
            }
        }
    }
}

/// CADisplayLink keeps its target alive; this stands in for the engine and ends the link once the engine is gone.
private final class DisplayLinkProxy: NSObject {
    private let tick: () -> Bool
    init(tick: @escaping () -> Bool) { self.tick = tick }
    @objc func fire(_ link: CADisplayLink) { if !tick() { link.invalidate() } }
}
