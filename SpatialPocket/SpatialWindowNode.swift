import SwiftUI
import UIKit
import ARKit
import AVFoundation
import Photos
import WebKit

/// Orientation of a flat surface: yaw about world-up (0 = facing +Z), then a small pitch (+ = facing up).
struct SurfaceBasis {
    let right: SIMD3<Float>
    let up: SIMD3<Float>
    let normal: SIMD3<Float> // points out of the screen, toward the viewer

    init(yaw: Float, pitch: Float) {
        let sy = sin(yaw), cy = cos(yaw), sp = sin(pitch), cp = cos(pitch)
        right = SIMD3<Float>(cy, 0, -sy)
        up = SIMD3<Float>(-sy * sp, cp, -cy * sp)
        normal = SIMD3<Float>(sy * cp, sp, cy * cp)
    }

    static func wrap(_ angle: Float) -> Float { atan2(sin(angle), cos(angle)) }
}

/// Container whose only touchable parts are its visible children, wherever they sit: the corner handle and the
/// tilt edges live outside the window's rectangle, and the empty area around it must not block windows behind.
final class SpatialRootView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains {
            !$0.isHidden && $0.alpha > 0.01 && $0.isUserInteractionEnabled
                && $0.point(inside: convert(point, to: $0), with: event)
        }
    }
}

/// visionOS-style `)` arc just outside the window's bottom-right corner; drag it to resize.
final class CornerResizeHandle: UIView {
    private static let pad: CGFloat = 14    // how far the touch area runs along each edge before the corner
    private static let reach: CGFloat = 78  // touch radius measured from the centre of the rounded corner
    private let arc = CAShapeLayer()
    private var innerRadius: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        arc.fillColor = nil
        arc.lineCap = .round
        arc.contentsScale = UIScreen.main.scale
        layer.addSublayer(arc)
        setActive(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `corner` is the window's bottom-right corner in the parent's coordinates.
    func place(corner: CGPoint, cornerRadius: CGFloat) {
        let pad = CornerResizeHandle.pad, side = pad + CornerResizeHandle.reach
        innerRadius = cornerRadius + 3
        frame = CGRect(x: corner.x - cornerRadius - pad, y: corner.y - cornerRadius - pad, width: side, height: side)
        arc.path = UIBezierPath(arcCenter: CGPoint(x: pad, y: pad), radius: cornerRadius + 14,
                                startAngle: .pi * 0.04, endAngle: .pi * 0.46, clockwise: true).cgPath
    }

    /// Only the ring outside the window: the page's own bottom-right button (YouTube fullscreen) must stay tappable.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard bounds.contains(point) else { return false }
        let d = hypot(max(0, point.x - CornerResizeHandle.pad), max(0, point.y - CornerResizeHandle.pad))
        return d > innerRadius && d < CornerResizeHandle.reach
    }

    func setActive(_ on: Bool) {
        arc.strokeColor = (on ? UIColor.systemCyan : UIColor.white.withAlphaComponent(0.72)).cgColor
        arc.lineWidth = on ? 7 : 5
    }
}

// MARK: - Spatial Window Node (Full 3D World Coordinates + Homography!)
@MainActor
final class SpatialWindowNode {
    static let landscape = CGSize(width: 960, height: 540)
    static let portrait = CGSize(width: 500, height: 888)

    let model: SpatialWindowModel
    let rootView = SpatialRootView()
    let screenWrap = UIView()
    let closeBtn = UIButton(type: .custom)
    let gearBtn = UIButton(type: .custom) // primary window only
    let homeBtn = UIButton(type: .custom) // secondary windows only
    let rotateBtn = UIButton(type: .custom)
    let dragPill = UIView()
    let dragHandle = UIView()
    let resizeHandle = CornerResizeHandle(frame: .zero)
    let tiltStrips = [UIView(), UIView()]

    // Curved-glass look: drawn on top of the page, never touching its layout or hit-testing.
    private let rim = CAShapeLayer()
    private let shade = CAGradientLayer()

    var webView: WKWebView?
    var micObserver: NSKeyValueObservation?
    var galleryHost: UIHostingController<AnyView>?
    var player: AVPlayer?
    var videoOutput: AVPlayerItemVideoOutput? // tiny frames for the ambilight only
    var voice: SpatialVoice?
    var pcView: PCStreamView?
    var photoRequest: PHImageRequestID?

    var baseWidth: CGFloat = SpatialWindowNode.landscape.width
    var screenHeight: CGFloat = SpatialWindowNode.landscape.height
    var physicalWidth: Float = 1.45
    var userScale: CGFloat = 1.0
    var isVideoFullscreenExpanded = false
    var expand: CGFloat = 1.0 // eases toward 1.48 while a video is fullscreen
    var isMorphing = false // turning between landscape and portrait
    var cornerRadius: CGFloat { screenHeight > baseWidth ? 34 : 24 }

    /// What turning the window re-flows. Photos and videos have their own shape, so they don't turn.
    var turnableContent: UIView? { webView ?? galleryHost?.view ?? pcView }

    // World placement (AR). The surface basis is always derived from yaw/pitch, so it can't drift or skew.
    // A window at rest hangs on an ARAnchor and follows ARKit's corrections to it; a held one has none.
    var anchor: ARAnchor?
    var anchorPose: (pos: SIMD3<Float>, yaw: Float)? // where ARKit says the anchor is now, until the window got there
    var isHeld = false
    var worldPos = SIMD3<Float>(0, 0, -1.65)
    var yaw: Float = 0
    var pitch: Float = 0
    var basis: SurfaceBasis { SurfaceBasis(yaw: yaw, pitch: pitch) }

    // Placement in OLED Black mode (screen offset + tilt relative to facing you)
    var blackOffset = CGPoint.zero
    var blackYaw: Float = 0
    var blackPitch: Float = 0

    // Drag / wall-snap: where the window is heading, and the free pose it returns to when it leaves the wall
    struct Goal {
        var pos: SIMD3<Float>
        var yaw: Float
        var pitch: Float
    }
    var goal: Goal?
    var easeUntil: TimeInterval = 0
    var isWallSnapped = false
    var freeDistance: Float = 1.65
    var freeYaw: Float = 0
    var freePitch: Float = 0

    // Projection: tremor filter, and what is on screen now (an unchanged window costs no layer write)
    var steady = SteadyQuad()
    var lastQuad: ScreenQuad?

    // Ambilight: the light this window gives off, easing toward its last sample
    static let white = SIMD3<Float>(repeating: 1)
    var light = SpatialWindowNode.white
    var lightGoal = SpatialWindowNode.white
    private var shownLight = SpatialWindowNode.white
    var nextLightSample: TimeInterval = 0

    // 8D sound: what the page was last told
    var webIsRouted = false
    var lastEar = SIMD3<Float>(repeating: 0)
    var lastEarSent: TimeInterval = 0

    init(model: SpatialWindowModel) {
        self.model = model
    }

    // MARK: Layout

    /// Places the screen and everything around it. Turning the window calls this twice: for the old shape, still centred
    /// where it was (`origin`), and inside the animation for the new one.
    func layout(_ size: CGSize, at origin: CGPoint = .zero, cornerRadius radius: CGFloat) {
        let w = size.width, h = size.height
        func at(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: origin.x + x, y: origin.y + y, width: width, height: height)
        }
        screenWrap.frame = at(0, 0, w, h)
        screenWrap.layer.cornerRadius = radius

        let barY = h + 12
        let pillW = min(w * 0.42, 240)
        let pillX = (w - pillW) * 0.5
        dragPill.frame = at(pillX, barY + 12, pillW, 8)
        dragPill.layer.shadowPath = UIBezierPath(roundedRect: dragPill.bounds, cornerRadius: 4).cgPath
        dragHandle.frame = at(pillX - 16, barY - 6, pillW + 32, 44)
        resizeHandle.place(corner: CGPoint(x: origin.x + w, y: origin.y + h), cornerRadius: radius)
        for (strip, x) in zip(tiltStrips, [CGFloat(-40), w + 4]) {
            strip.frame = at(x, h * 0.16, 36, h * 0.62)
            strip.subviews.first?.frame = CGRect(x: 15.5, y: strip.bounds.midY - 50, width: 5, height: 100)
        }
        closeBtn.frame = at(pillX - 48, barY, 32, 32)
        gearBtn.frame = at(pillX - 88, barY, 32, 32)
        homeBtn.frame = gearBtn.frame
        rotateBtn.frame = at(pillX - 128, barY, 32, 32)
    }

    /// Sizes the 3D surface itself. Bounds, not frame: the view carries a perspective transform.
    func setSize(_ size: CGSize) {
        baseWidth = size.width
        screenHeight = size.height
        rootView.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height + 365)
    }

    /// While turning, the window is a plain rounded rectangle; `applyCurve` brings the glass look back afterwards.
    func setPlainLook() {
        screenWrap.layer.mask = nil
        screenWrap.layer.masksToBounds = true
        shade.isHidden = true
        rim.isHidden = true
        rootView.layer.shadowOpacity = 0
    }

    /// Tints the glow around the window; skipped while the colour stands still.
    func showLight() {
        guard simd_distance(light, shownLight) > 0.004 else { return }
        shownLight = light
        rootView.layer.shadowColor = UIColor(red: CGFloat(light.x), green: CGFloat(light.y), blue: CGFloat(light.z), alpha: 1).cgColor
    }

    // MARK: Look

    func installSurfaceLayers() {
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 0.5)
        shade.colors = [0.50, 0.16, 0.0, 0.0, 0.16, 0.50].map { UIColor.black.withAlphaComponent($0).cgColor }
        shade.locations = [0, 0.07, 0.26, 0.74, 0.93, 1]
        shade.zPosition = 1 // above the web page / video, which are added later
        screenWrap.layer.addSublayer(shade)

        rim.fillColor = nil
        rim.strokeColor = UIColor(red: 0.80, green: 0.95, blue: 1.0, alpha: 0.55).cgColor
        rim.lineWidth = 1.6
        rim.contentsScale = UIScreen.main.scale
        rootView.layer.insertSublayer(rim, above: screenWrap.layer)
    }

    /// Gentle concave screen: top and bottom edges bow toward the middle, sides shade off. `curve` 0...1, 0 = flat.
    func applyCurve(_ curve: CGFloat, keyboardFrame: CGRect?) {
        let path = Self.outline(width: baseWidth, height: screenHeight, radius: cornerRadius, curve: curve)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if curve > 0.01 {
            // One clip only: the curved mask replaces the rounded-corner clip instead of stacking on it.
            let mask = (screenWrap.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.contentsScale = UIScreen.main.scale
            mask.path = path
            screenWrap.layer.mask = mask
            screenWrap.layer.cornerRadius = 0
            screenWrap.layer.masksToBounds = false
        } else {
            screenWrap.layer.mask = nil
            screenWrap.layer.cornerRadius = cornerRadius
            screenWrap.layer.masksToBounds = true
        }
        shade.frame = CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight)
        shade.opacity = Float(curve)
        shade.isHidden = curve <= 0.01
        rim.path = path
        rim.isHidden = false
        rootView.layer.shadowOpacity = 0.28
        CATransaction.commit()
        updateShadow(keyboardFrame: keyboardFrame)
    }

    /// Explicit outline, so iOS doesn't re-derive the glow from the live page's pixels on every frame.
    func updateShadow(keyboardFrame: CGRect?) {
        guard let screen = rim.path else { return }
        let path = UIBezierPath(cgPath: screen)
        path.append(UIBezierPath(roundedRect: dragPill.frame, cornerRadius: 4))
        if let kb = keyboardFrame { path.append(UIBezierPath(roundedRect: kb, cornerRadius: 26)) }
        rootView.layer.shadowPath = path.cgPath
    }

    static func outline(width w: CGFloat, height h: CGFloat, radius r: CGFloat, curve: CGFloat) -> CGPath {
        // Narrow windows span less of the cylinder, so they bow less.
        let dip: CGFloat = curve * h * 0.06 * min(1, w / 960)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w - r, y: 0), controlPoint: CGPoint(x: w * 0.5, y: dip * 2))
        p.addArc(withCenter: CGPoint(x: w - r, y: r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addArc(withCenter: CGPoint(x: w - r, y: h - r), radius: r, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        p.addQuadCurve(to: CGPoint(x: r, y: h), controlPoint: CGPoint(x: w * 0.5, y: h - dip * 2))
        p.addArc(withCenter: CGPoint(x: r, y: h - r), radius: r, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(withCenter: CGPoint(x: r, y: r), radius: r, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
        p.close()
        return p.cgPath
    }

    // MARK: Geometry

    /// Jump to the new place at once instead of gliding there.
    func invalidate() {
        lastQuad = nil
        steady.reset()
    }

    /// Moves toward the drag goal: instantly while free (stays under the finger), eased when joining/leaving a wall.
    func stepTowardGoal(now: TimeInterval, held: Bool) {
        guard let g = goal else { return }
        let dYaw = SurfaceBasis.wrap(g.yaw - yaw)
        let settled = simd_distance(g.pos, worldPos) < 0.002 && abs(dYaw) < 0.003 && abs(g.pitch - pitch) < 0.003
        if !settled && (isWallSnapped || now < easeUntil) {
            worldPos += (g.pos - worldPos) * 0.28
            yaw += dYaw * 0.28
            pitch += (g.pitch - pitch) * 0.28
            return
        }
        worldPos = g.pos
        yaw = g.yaw
        pitch = g.pitch
        if !held { goal = nil }
    }

    /// Glides to where ARKit now says the anchor is: its corrections are small but sudden.
    func stepTowardAnchor() {
        guard let a = anchorPose, goal == nil, !isHeld else { return }
        let dYaw = SurfaceBasis.wrap(a.yaw - yaw)
        worldPos += (a.pos - worldPos) * 0.08
        yaw += dYaw * 0.08
        if simd_distance(a.pos, worldPos) < 0.0005 && abs(dYaw) < 0.0005 { anchorPose = nil }
    }

    /// Black mode has no camera, so the window tilts about its own centre as seen from the default viewing distance.
    func blackQuad(center: CGPoint, scale s: CGFloat) -> ScreenQuad {
        let b = SurfaceBasis(yaw: blackYaw, pitch: blackPitch)
        let hw = Float(baseWidth * s * 0.5), hh = Float(screenHeight * s * 0.5)
        let eye = 1.65 / physicalWidth * hw * 2 // viewing distance in the same points
        func corner(_ x: Float, _ y: Float) -> CGPoint {
            let v = b.right * (x * hw) + b.up * (y * hh)
            let f = eye / (eye - v.z)
            return CGPoint(x: center.x + CGFloat(v.x * f), y: center.y - CGFloat(v.y * f))
        }
        return ScreenQuad(tl: corner(-1, 1), tr: corner(1, 1), br: corner(1, -1), bl: corner(-1, -1))
    }

    // MARK: Lifecycle

    /// Stops everything the window owns; without it audio, downloads or the PC socket can outlive the window.
    func teardown() {
        if let req = photoRequest { PHImageManager.default().cancelImageRequest(req) }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        pcView?.stop()
        micObserver = nil
        if let wv = webView {
            wv.stopLoading()
            wv.pauseAllMediaPlayback(completionHandler: nil)
            wv.configuration.userContentController.removeAllScriptMessageHandlers()
        }
        galleryHost?.rootView = AnyView(EmptyView())
        rootView.removeFromSuperview()
    }
}
