import SwiftUI
import UIKit
import ARKit
import AVFoundation
import Photos
import WebKit

/// A window's four projected corners on screen.
struct ScreenQuad {
    var tl: CGPoint
    var tr: CGPoint
    var br: CGPoint
    var bl: CGPoint

    func maxDelta(to o: ScreenQuad) -> CGFloat {
        max(max(hypot(tl.x - o.tl.x, tl.y - o.tl.y), hypot(tr.x - o.tr.x, tr.y - o.tr.y)),
            max(hypot(br.x - o.br.x, br.y - o.br.y), hypot(bl.x - o.bl.x, bl.y - o.bl.y)))
    }
}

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
    private let innerRadius: CGFloat

    /// `corner` is the window's bottom-right corner in the parent's coordinates.
    init(corner: CGPoint, cornerRadius: CGFloat) {
        innerRadius = cornerRadius + 3
        let side = CornerResizeHandle.pad + CornerResizeHandle.reach
        super.init(frame: CGRect(x: corner.x - cornerRadius - CornerResizeHandle.pad, y: corner.y - cornerRadius - CornerResizeHandle.pad, width: side, height: side))
        arc.path = UIBezierPath(arcCenter: CGPoint(x: CornerResizeHandle.pad, y: CornerResizeHandle.pad), radius: cornerRadius + 14,
                                startAngle: .pi * 0.04, endAngle: .pi * 0.46, clockwise: true).cgPath
        arc.fillColor = nil
        arc.lineCap = .round
        arc.contentsScale = UIScreen.main.scale
        layer.addSublayer(arc)
        setActive(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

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
    static let cornerRadius: CGFloat = 24

    let model: SpatialWindowModel
    let rootView = SpatialRootView()
    let screenWrap = UIView()
    let closeBtn = UIButton(type: .custom)
    let gearBtn = UIButton(type: .custom) // primary window only
    let homeBtn = UIButton(type: .custom) // secondary windows only
    let dragPill = UIView()

    // Curved-glass look: drawn on top of the page, never touching its layout or hit-testing.
    private let rim = CAShapeLayer()
    private let shade = CAGradientLayer()

    var webView: WKWebView?
    var galleryHost: UIHostingController<AnyView>?
    var player: AVPlayer?
    var pcView: PCStreamView?
    var photoRequest: PHImageRequestID?

    var baseWidth: CGFloat = 960
    var screenHeight: CGFloat = 540
    var physicalWidth: Float = 1.45
    var userScale: CGFloat = 1.0
    var isVideoFullscreenExpanded = false
    var expand: CGFloat = 1.0 // eases toward 1.48 while a video is fullscreen

    // World placement (AR). The surface basis is always derived from yaw/pitch, so it can't drift or skew.
    var anchor: ARAnchor?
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

    // Deadband lock cache
    var lastQuad: ScreenQuad?
    var isLocked = false

    init(model: SpatialWindowModel) {
        self.model = model
    }

    // MARK: Look

    func installSurfaceLayers() {
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 0.5)
        shade.colors = [0.50, 0.16, 0.0, 0.0, 0.16, 0.50].map { UIColor.black.withAlphaComponent($0).cgColor }
        shade.locations = [0, 0.07, 0.26, 0.74, 0.93, 1]
        shade.frame = CGRect(x: 0, y: 0, width: baseWidth, height: screenHeight)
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
        let path = Self.outline(width: baseWidth, height: screenHeight, curve: curve)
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
            screenWrap.layer.cornerRadius = Self.cornerRadius
            screenWrap.layer.masksToBounds = true
        }
        shade.opacity = Float(curve)
        shade.isHidden = curve <= 0.01
        rim.path = path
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

    static func outline(width w: CGFloat, height h: CGFloat, curve: CGFloat) -> CGPath {
        let r = cornerRadius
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

    func invalidate() {
        lastQuad = nil
        isLocked = false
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
        if let wv = webView {
            wv.stopLoading()
            wv.pauseAllMediaPlayback(completionHandler: nil)
            wv.configuration.userContentController.removeAllScriptMessageHandlers()
        }
        galleryHost?.rootView = AnyView(EmptyView())
        rootView.removeFromSuperview()
    }
}
