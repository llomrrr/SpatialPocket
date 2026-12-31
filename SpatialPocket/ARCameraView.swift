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
    static func computeTransform(width w: CGFloat, height h: CGFloat, dst: [CGPoint]) -> CATransform3D? {
        guard dst.count == 4, w > 1, h > 1 else { return nil }
        let src: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: w, y: 0),
            CGPoint(x: w, y: h),
            CGPoint(x: 0, y: h)
        ]

        var a = Array(repeating: Array(repeating: 0.0, count: 8), count: 8)
        var b = Array(repeating: 0.0, count: 8)

        for i in 0..<4 {
            let sx = Double(src[i].x), sy = Double(src[i].y)
            let dx = Double(dst[i].x), dy = Double(dst[i].y)
            a[i * 2]     = [sx, sy, 1, 0, 0, 0, -dx * sx, -dx * sy]
            b[i * 2]     = dx
            a[i * 2 + 1] = [0, 0, 0, sx, sy, 1, -dy * sx, -dy * sy]
            b[i * 2 + 1] = dy
        }

        // Gaussian elimination with partial pivoting
        for col in 0..<8 {
            var pivot = col
            var maxVal = abs(a[col][col])
            for row in (col + 1)..<8 {
                let v = abs(a[row][col])
                if v > maxVal { maxVal = v; pivot = row }
            }
            if maxVal < 1e-6 { return nil }
            if pivot != col {
                a.swapAt(col, pivot)
                b.swapAt(col, pivot)
            }
            let div = a[col][col]
            for j in col..<8 { a[col][j] /= div }
            b[col] /= div
            for row in 0..<8 where row != col {
                let f = a[row][col]
                for j in col..<8 { a[row][j] -= f * a[col][j] }
                b[row] -= f * b[col]
            }
        }

        var t = CATransform3DIdentity
        t.m11 = CGFloat(b[0]); t.m21 = CGFloat(b[1]); t.m41 = CGFloat(b[2])
        t.m12 = CGFloat(b[3]); t.m22 = CGFloat(b[4]); t.m42 = CGFloat(b[5])
        t.m14 = CGFloat(b[6]); t.m24 = CGFloat(b[7]); t.m44 = 1.0
        return t
    }
}

// MARK: - Orientation-independent head tracker for OLED Black mode
final class HeadRotationTracker {
    private let motion = CMMotionManager()
    private var refRot: CMRotationMatrix?
    private(set) var deltaYaw: Float = 0
    private(set) var deltaPitch: Float = 0
    private var isRunning = false

    func start() {
        guard !isRunning, motion.isDeviceMotionAvailable else { return }
        isRunning = true
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        isRunning = false
        refRot = nil
    }

    func recenter() {
        refRot = motion.deviceMotion?.attitude.rotationMatrix
        deltaYaw = 0
        deltaPitch = 0
    }

    func update() {
        guard let dm = motion.deviceMotion else { return }
        let cur = dm.attitude.rotationMatrix
        if refRot == nil { refRot = cur }
        guard let r = refRot else { return }

        // Camera direction (-device Z) in the gravity frame (Z up). Using only this vector keeps yaw/pitch
        // correct in landscape left/right and portrait; the old device-X/Y projection swapped/inverted them in landscape.
        let (yaw, pitch) = Self.yawPitch(cur)
        let (refYaw, refPitch) = Self.yawPitch(r)
        var d = refYaw - yaw // turning right = clockwise from above = yaw decreasing -> positive
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        deltaYaw = d
        deltaPitch = pitch - refPitch // looking up -> positive
    }

    private static func yawPitch(_ m: CMRotationMatrix) -> (Float, Float) {
        let fx = Float(-m.m31), fy = Float(-m.m32), fz = Float(-m.m33)
        return (atan2(fy, fx), asin(max(-1, min(1, fz))))
    }
}

// MARK: - Soft white floor glow for OLED Black mode
final class SoftWhiteFloorGlowView: UIView {
    private let grad = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        grad.type = .radial
        grad.colors = [
            UIColor.white.withAlphaComponent(0.18).cgColor,
            UIColor.white.withAlphaComponent(0.07).cgColor,
            UIColor.clear.cgColor
        ]
        grad.locations = [0.0, 0.45, 1.0]
        grad.startPoint = CGPoint(x: 0.5, y: 0.5)
        grad.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(grad)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grad.frame = bounds
        CATransaction.commit()
    }
}

// MARK: - Dynamic Optical Dual-Lens Overlay (Curve slider actually bends lenses!)
final class VRLensOverlayView: UIView {
    private let maskLayer = CAShapeLayer()
    private let leftVignette = CAGradientLayer()
    private let rightVignette = CAGradientLayer()
    var curveAmount: CGFloat = 0.16 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        maskLayer.fillRule = .evenOdd
        layer.mask = maskLayer

        for v in [leftVignette, rightVignette] {
            v.type = .radial
            v.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.52).cgColor]
            v.locations = [0.0, 0.72, 1.0]
            v.startPoint = CGPoint(x: 0.5, y: 0.5)
            v.endPoint = CGPoint(x: 1.0, y: 1.0)
        }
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
        maskLayer.path = path.cgPath
        CATransaction.commit()
    }
}

// MARK: - Pure UIKit Settings Panel (100% Touch + PS4 + Mouse clickable)
final class PrimarySettingsPanelView: UIView {
    var onAction: ((String) -> Void)?
    var onCameraDim: ((Float) -> Void)?
    var onVRIPD: ((CGFloat) -> Void)?
    var onVRScale: ((CGFloat) -> Void)?
    var onVRCurve: ((CGFloat) -> Void)?
    var onVRCamZoom: ((CGFloat) -> Void)?

    private let envBtn = UIButton(type: .custom)
    private let vrBtn = UIButton(type: .custom)
    private let ps4Badge = UILabel()
    private let dimSlider = UISlider()
    private let ipdSlider = UISlider()
    private let sizeSlider = UISlider()
    private let curveSlider = UISlider()
    private let camZoomSlider = UISlider()

    private let dimValue = UILabel()
    private let ipdValue = UILabel()
    private let sizeValue = UILabel()
    private let curveValue = UILabel()
    private let camZoomValue = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor = .clear
        layer.cornerRadius = 24
        layer.masksToBounds = true
        layer.borderWidth = 1.0
        layer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let tint = UIView()
        tint.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 10

        let title = UILabel()
        title.text = "DeepIn Settings"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = .white

        ps4Badge.text = "PS4: Off"
        ps4Badge.font = .systemFont(ofSize: 12, weight: .bold)
        ps4Badge.textColor = UIColor.white.withAlphaComponent(0.85)
        ps4Badge.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        ps4Badge.layer.cornerRadius = 11
        ps4Badge.clipsToBounds = true
        ps4Badge.textAlignment = .center
        ps4Badge.widthAnchor.constraint(equalToConstant: 88).isActive = true
        ps4Badge.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let doneBtn = makePillButton(title: "Done", actionId: "done", accent: true)
        doneBtn.widthAnchor.constraint(equalToConstant: 84).isActive = true

        header.addArrangedSubview(title)
        header.addArrangedSubview(UIView())
        header.addArrangedSubview(ps4Badge)
        header.addArrangedSubview(doneBtn)
        stack.addArrangedSubview(header)

        let row1 = UIStackView()
        row1.axis = .horizontal
        row1.spacing = 10
        row1.distribution = .fillEqually
        [makePillButton(title: "YouTube", actionId: "youtube"),
         makePillButton(title: "Instagram", actionId: "instagram"),
         makePillButton(title: "Gallery", actionId: "gallery"),
         makePillButton(title: "Web", actionId: "web"),
         makePillButton(title: "PC Share", actionId: "pc_share")].forEach { row1.addArrangedSubview($0) }
        stack.addArrangedSubview(row1)

        let row2 = UIStackView()
        row2.axis = .horizontal
        row2.spacing = 10
        row2.distribution = .fillEqually
        configurePill(envBtn, title: "Mode: AR", accent: false)
        envBtn.accessibilityIdentifier = "toggle_env"
        envBtn.addTarget(self, action: #selector(buttonAction(_:)), for: .touchUpInside)

        configurePill(vrBtn, title: "Enter VR", accent: false)
        vrBtn.accessibilityIdentifier = "toggle_vr"
        vrBtn.addTarget(self, action: #selector(buttonAction(_:)), for: .touchUpInside)

        [envBtn, vrBtn,
         makePillButton(title: "Keyboard", actionId: "keyboard"),
         makePillButton(title: "Recenter", actionId: "recenter")].forEach { row2.addArrangedSubview($0) }
        stack.addArrangedSubview(row2)

        stack.addArrangedSubview(makeSliderRow(label: "Camera Brightness", slider: dimSlider, valueLabel: dimValue, min: 0, max: 0.95, tag: 1))
        stack.addArrangedSubview(makeSliderRow(label: "VR Eye Gap (IPD)", slider: ipdSlider, valueLabel: ipdValue, min: -80, max: 80, tag: 2))
        stack.addArrangedSubview(makeSliderRow(label: "VR Screen Size", slider: sizeSlider, valueLabel: sizeValue, min: 0.55, max: 1.35, tag: 3))
        stack.addArrangedSubview(makeSliderRow(label: "VR Lens Curve", slider: curveSlider, valueLabel: curveValue, min: 0.0, max: 0.45, tag: 4))
        stack.addArrangedSubview(makeSliderRow(label: "VR Cam Zoom (FOV)", slider: camZoomSlider, valueLabel: camZoomValue, min: 0.60, max: 1.00, tag: 5))

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
    }

    private func configurePill(_ btn: UIButton, title: String, accent: Bool) {
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        btn.setTitleColor(accent ? .black : .white, for: .normal)
        btn.backgroundColor = accent ? UIColor.white.withAlphaComponent(0.92) : UIColor.white.withAlphaComponent(0.16)
        btn.layer.cornerRadius = 16
        btn.layer.borderWidth = 1
        btn.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        btn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
    }

    private func makePillButton(title: String, actionId: String, accent: Bool = false) -> UIButton {
        let btn = UIButton(type: .custom)
        configurePill(btn, title: title, accent: accent)
        btn.accessibilityIdentifier = actionId
        btn.addTarget(self, action: #selector(buttonAction(_:)), for: .touchUpInside)
        return btn
    }

    private func makeSliderRow(label: String, slider: UISlider, valueLabel: UILabel, min: Float, max: Float, tag: Int) -> UIView {
        let wrap = UIView()
        wrap.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        wrap.layer.cornerRadius = 14
        wrap.heightAnchor.constraint(equalToConstant: 54).isActive = true

        let lbl = UILabel()
        lbl.text = label
        lbl.font = .systemFont(ofSize: 14, weight: .semibold)
        lbl.textColor = .white
        lbl.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = .systemFont(ofSize: 13, weight: .bold)
        valueLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        valueLabel.textAlignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        slider.minimumValue = min
        slider.maximumValue = max
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        slider.tag = tag
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)

        wrap.addSubview(lbl)
        wrap.addSubview(valueLabel)
        wrap.addSubview(slider)

        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 7),
            lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 14),
            valueLabel.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -14),
            slider.topAnchor.constraint(equalTo: lbl.bottomAnchor, constant: 2),
            slider.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 14),
            slider.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -14)
        ])
        return wrap
    }

    func sync(from state: AppState) {
        envBtn.setTitle("Mode: \(state.envMode.rawValue)", for: .normal)
        vrBtn.setTitle(state.isVRMode ? "Exit VR" : "Enter VR", for: .normal)
        vrBtn.backgroundColor = state.isVRMode ? UIColor.systemCyan.withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.16)
        vrBtn.setTitleColor(state.isVRMode ? .black : .white, for: .normal)
        ps4Badge.text = state.ps4Connected ? "PS4: ON" : "PS4: Off"
        ps4Badge.textColor = state.ps4Connected ? .systemGreen : UIColor.white.withAlphaComponent(0.75)

        dimSlider.value = state.cameraDim
        dimValue.text = "\(Int((1.0 - state.cameraDim) * 100))%"
        ipdSlider.value = Float(state.vrIPD)
        ipdValue.text = "\(Int(state.vrIPD))"
        sizeSlider.value = Float(state.vrScale)
        sizeValue.text = String(format: "%.2fx", state.vrScale)
        curveSlider.value = Float(state.vrCurve)
        curveValue.text = String(format: "%.2f", state.vrCurve)
        camZoomSlider.value = Float(state.vrCameraZoom)
        camZoomValue.text = String(format: "%.2fx", state.vrCameraZoom)
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        guard let v = gr.view else { return }
        UIView.animate(withDuration: 0.12) {
            v.layer.borderColor = (gr.state == .began || gr.state == .changed)
                ? UIColor.systemCyan.cgColor
                : UIColor.white.withAlphaComponent(0.18).cgColor
        }
    }

    @objc private func buttonAction(_ sender: UIButton) {
        let orig = sender.backgroundColor
        UIView.animate(withDuration: 0.08, animations: {
            sender.transform = CGAffineTransform(scaleX: 0.95, y: 0.95)
            sender.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        }) { _ in
            UIView.animate(withDuration: 0.12) {
                sender.transform = .identity
                sender.backgroundColor = orig
            }
        }
        onAction?(sender.accessibilityIdentifier ?? "")
    }

    @objc private func sliderChanged(_ sender: UISlider) {
        switch sender.tag {
        case 1: dimValue.text = "\(Int((1.0 - sender.value) * 100))%"; onCameraDim?(sender.value)
        case 2: ipdValue.text = "\(Int(sender.value))"; onVRIPD?(CGFloat(sender.value))
        case 3: sizeValue.text = String(format: "%.2fx", sender.value); onVRScale?(CGFloat(sender.value))
        case 4: curveValue.text = String(format: "%.2f", sender.value); onVRCurve?(CGFloat(sender.value))
        case 5: camZoomValue.text = String(format: "%.2fx", sender.value); onVRCamZoom?(CGFloat(sender.value))
        default: break
        }
    }

    @discardableResult
    func pressAt(localPoint pt: CGPoint) -> Bool {
        if let btn = hitTest(pt, with: nil) as? UIButton {
            btn.sendActions(for: .touchUpInside)
            return true
        }
        for s in [dimSlider, ipdSlider, sizeSlider, curveSlider, camZoomSlider] {
            let f = s.convert(s.bounds.insetBy(dx: -8, dy: -20), to: self)
            if f.contains(pt) {
                let spt = s.convert(pt, from: self)
                let frac = max(0, min(1, Float(spt.x / max(s.bounds.width, 1))))
                s.value = s.minimumValue + frac * (s.maximumValue - s.minimumValue)
                s.sendActions(for: .valueChanged)
                return true
            }
        }
        return false
    }
}

// MARK: - Spatial Window Node (Full 3D World Coordinates + Homography!)
final class SpatialWindowNode {
    let model: SpatialWindowModel
    let rootView = UIView()
    let screenWrap = UIView()
    let closeBtn = UIButton(type: .custom)
    let gearBtn = UIButton(type: .custom)
    let dragPill = UIView()

    var webView: WKWebView?
    var galleryHost: UIHostingController<AnyView>?
    var imageView: UIImageView?
    var player: AVPlayer?
    var playerLayer: AVPlayerLayer?
    var pcView: PCStreamView?
    var settingsPanel: PrimarySettingsPanelView?
    var keyboardView: GlassKeyboardView?

    var baseWidth: CGFloat = 960
    var screenHeight: CGFloat = 540
    var physicalWidth: Float = 1.45
    var userScale: CGFloat = 1.0
    var isVideoFullscreenExpanded = false

    // World placement (AR + OLED Black)
    var anchor: ARAnchor?
    var worldPos = SIMD3<Float>(0, 0, -1.65)
    var rightVec = SIMD3<Float>(1, 0, 0)
    var upVec = SIMD3<Float>(0, 1, 0)
    var blackOffset = CGPoint.zero

    // Deadband lock cache (4 corners!)
    var lastCorners: [CGPoint] = []
    var isLocked = false

    init(model: SpatialWindowModel) {
        self.model = model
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

    final class Coordinator: NSObject, ARSessionDelegate, WKScriptMessageHandler, WKNavigationDelegate {
        let appState: AppState
        private var cancellables = Set<AnyCancellable>()

        private weak var containerView: UIView?
        private let leftEye = UIView()
        private let arView = ARView(frame: .zero)
        private let leftDimView = UIView()
        private let leftGlowFloor = SoftWhiteFloorGlowView()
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
        private var nodes: [UUID: SpatialWindowNode] = [:]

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
          var fsEl = null;
          function post(m){ try { window.webkit.messageHandlers.spatialFS.postMessage(m); } catch(_){} }
          function fire(el){
            el.dispatchEvent(new Event('fullscreenchange', {bubbles:true}));
            el.dispatchEvent(new Event('webkitfullscreenchange', {bubbles:true}));
          }
          function addStyle(){
            if (document.getElementById('sp-fs-style')) return;
            var st = document.createElement('style');
            st.id = 'sp-fs-style';
            st.textContent = 'html.sp-fs, html.sp-fs body { overflow:hidden!important; } .sp-fs-el { position:fixed!important; inset:0!important; width:100vw!important; height:100vh!important; max-width:none!important; max-height:none!important; margin:0!important; transform:none!important; z-index:2147483647!important; background:#000!important; } .sp-fs-el video { left:0!important; top:0!important; width:100%!important; height:100%!important; object-fit:contain!important; }';
            (document.head || document.documentElement).appendChild(st);
          }
          function enter(el){
            if (!el || fsEl === el) return Promise.resolve();
            if (fsEl) fsEl.classList.remove('sp-fs-el');
            addStyle();
            fsEl = el;
            el.classList.add('sp-fs-el');
            document.documentElement.classList.add('sp-fs');
            post('enter');
            fire(el);
            return Promise.resolve();
          }
          function exit(){
            var el = fsEl;
            if (!el) return Promise.resolve();
            fsEl = null;
            el.classList.remove('sp-fs-el');
            document.documentElement.classList.remove('sp-fs');
            post('exit');
            fire(el);
            return Promise.resolve();
          }
          Element.prototype.requestFullscreen = function(){ return enter(this); };
          Element.prototype.webkitRequestFullscreen = function(){ return enter(this); };
          Element.prototype.webkitRequestFullScreen = Element.prototype.webkitRequestFullscreen;
          HTMLVideoElement.prototype.webkitEnterFullscreen = function(){ enter(this.closest('.html5-video-player') || this.parentElement || this); };
          HTMLVideoElement.prototype.webkitEnterFullScreen = HTMLVideoElement.prototype.webkitEnterFullscreen;
          HTMLVideoElement.prototype.webkitExitFullscreen = exit;
          document.exitFullscreen = exit;
          document.webkitExitFullscreen = exit;
          document.webkitCancelFullScreen = exit;
          function getter(name, fn){ try { Object.defineProperty(Document.prototype, name, {get: fn, configurable: true}); } catch(_){} }
          ['fullscreenElement', 'webkitFullscreenElement', 'webkitCurrentFullScreenElement'].forEach(function(n){ getter(n, function(){ return fsEl; }); });
          ['fullscreenEnabled', 'webkitFullscreenEnabled'].forEach(function(n){ getter(n, function(){ return true; }); });
          ['fullscreen', 'webkitIsFullScreen'].forEach(function(n){ getter(n, function(){ return !!fsEl; }); });
          document.addEventListener('keydown', function(e){ if (e.key === 'Escape') exit(); }, true);
        })();
        """

        private let injectedJS = """
        (function(){
          if (window.__spInit) return;
          window.__spInit = true;
          function patchVideos(){
            document.querySelectorAll('video').forEach(function(v){
              v.setAttribute('playsinline','');
              v.setAttribute('webkit-playsinline','');
              v.playsInline = true;
            });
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
            }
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
            appState.toggleSettingsTrigger.sink { [weak self] in self?.toggleSettings() }.store(in: &cancellables)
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

            arView.session.delegate = self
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
            cursorDot.isUserInteractionEnabled = false
            cursorDot.isHidden = true
            leftEye.addSubview(cursorDot)

            startAR()
            layoutEyes()
            syncFromState()

            let link = CADisplayLink(target: self, selector: #selector(onTick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func startAR() {
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = [.horizontal, .vertical]
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                cfg.sceneReconstruction = .mesh
            }
            arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
        }

        // MARK: - ReplayKit Live Screen Copy (Left Half -> Right Half)
        private func startVRCaptureIfNeeded() {
            guard !isCapturingVR else { return }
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

                let z = max(0.55, min(1.0, appState.vrCameraZoom))
                arView.frame = leftEye.bounds
                arView.transform = CGAffineTransform(scaleX: z, y: z)
            } else {
                leftEye.frame = bounds
                rightEyeView.isHidden = true
                vrLensOverlay.isHidden = true

                arView.transform = .identity
                arView.frame = leftEye.bounds
            }

            leftDimView.frame = leftEye.bounds
            leftStage.frame = leftEye.bounds
            scanOverlay.frame = leftEye.bounds
            let boxSide = min(leftEye.bounds.width, leftEye.bounds.height) * 0.5
            scanBox.frame = CGRect(x: (leftEye.bounds.width - boxSide) * 0.5, y: (leftEye.bounds.height - boxSide) * 0.5 - 20,
                                   width: boxSide, height: boxSide)
            scanLabel.frame = CGRect(x: 0, y: scanBox.frame.maxY + 14, width: leftEye.bounds.width, height: 48)

            let glowW = leftEye.bounds.width * 0.85
            let glowH: CGFloat = vr ? 130 : 210
            leftGlowFloor.frame = CGRect(x: (leftEye.bounds.width - glowW) * 0.5, y: leftEye.bounds.height - glowH - 10, width: glowW, height: glowH)

            CATransaction.commit()
        }

        func syncFromState() {
            guard containerView != nil else { return }
            layoutEyes()

            if appState.isVRMode { startVRCaptureIfNeeded() } else { stopVRCaptureIfNeeded() }

            let isBlack = (appState.envMode == .black)
            if isBlack {
                if !arPaused { arView.session.pause(); arPaused = true }
                headTracker.start()
                arView.isHidden = true
                leftGlowFloor.alpha = 1
            } else {
                headTracker.stop()
                arView.isHidden = false
                leftGlowFloor.alpha = 0
                // pause() keeps the configuration, so a nil check alone never resumes the camera after Black mode.
                if arPaused, let cfg = arView.session.configuration {
                    arPaused = false
                    arView.session.run(cfg)
                } else if arView.session.configuration == nil {
                    startAR()
                }
            }

            leftDimView.alpha = isBlack ? 0 : CGFloat(appState.cameraDim)

            let currentIds = Set(appState.windows.map { $0.id })
            for (id, node) in nodes where !currentIds.contains(id) {
                node.player?.pause()
                node.pcView?.stop()
                if let anc = node.anchor { arView.session.remove(anchor: anc) }
                node.rootView.removeFromSuperview()
                nodes.removeValue(forKey: id)
            }

            for model in appState.windows {
                if let existing = nodes[model.id] {
                    if existing.model.isPrimary {
                        updatePrimarySettingsVisibility(existing)
                        existing.settingsPanel?.sync(from: appState)
                        updateKeyboardVisibility(existing)
                    }
                    continue
                }
                let node = buildNode(for: model)
                nodes[model.id] = node
                leftStage.addSubview(node.rootView)
            }
        }

        private func buildNode(for model: SpatialWindowModel) -> SpatialWindowNode {
            let node = SpatialWindowNode(model: model)

            switch model.kind {
            case .web(_, let isPortrait):
                node.baseWidth = isPortrait ? 500 : 960
                node.screenHeight = isPortrait ? 888 : 540
                node.physicalWidth = isPortrait ? 0.72 : 1.45
            case .gallery, .pcStream:
                node.baseWidth = 960
                node.screenHeight = 540
                node.physicalWidth = 1.45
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
            node.rootView.frame = CGRect(x: 0, y: 0, width: node.baseWidth, height: node.screenHeight + 365)
            node.rootView.backgroundColor = .clear

            node.screenWrap.frame = CGRect(x: 0, y: 0, width: node.baseWidth, height: node.screenHeight)
            node.screenWrap.layer.cornerRadius = 24
            node.screenWrap.layer.masksToBounds = true
            node.screenWrap.backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.06, alpha: 1)
            node.screenWrap.layer.borderWidth = 1.0
            node.screenWrap.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
            node.rootView.addSubview(node.screenWrap)

            // Soft white neon drop shadow
            node.rootView.layer.shadowColor = UIColor.white.cgColor
            node.rootView.layer.shadowOpacity = 0.28
            node.rootView.layer.shadowRadius = 22
            node.rootView.layer.shadowOffset = .zero

            let barY = node.screenHeight + 12
            let pillW = min(node.baseWidth * 0.42, 240)
            node.dragPill.frame = CGRect(x: (node.baseWidth - pillW) * 0.5, y: barY + 12, width: pillW, height: 8)
            node.dragPill.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            node.dragPill.layer.cornerRadius = 4
            node.dragPill.isUserInteractionEnabled = true
            node.rootView.addSubview(node.dragPill)

            // Hit area around drag pill for smooth dragging & pinch resizing
            let dragHandle = UIView(frame: CGRect(x: node.dragPill.frame.minX - 16, y: barY - 6, width: pillW + 32, height: 44))
            dragHandle.backgroundColor = .clear
            dragHandle.accessibilityIdentifier = model.id.uuidString
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDragPill(_:)))
            dragHandle.addGestureRecognizer(pan)
            dragHandle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handlePillHover(_:))))
            node.rootView.addSubview(dragHandle)

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            node.rootView.accessibilityIdentifier = model.id.uuidString
            node.rootView.addGestureRecognizer(pinch)

            node.closeBtn.frame = CGRect(x: node.dragPill.frame.minX - 48, y: barY, width: 32, height: 32)
            node.closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
            node.closeBtn.tintColor = .white
            node.closeBtn.backgroundColor = UIColor.white.withAlphaComponent(0.18)
            node.closeBtn.layer.cornerRadius = 16
            node.closeBtn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleBtnHover(_:))))
            node.closeBtn.addAction(UIAction { [weak self] _ in
                self?.appState.closeWindow(model.id)
            }, for: .touchUpInside)
            node.rootView.addSubview(node.closeBtn)

            if model.isPrimary {
                node.gearBtn.frame = CGRect(x: node.closeBtn.frame.minX - 40, y: barY, width: 32, height: 32)
                node.gearBtn.setImage(UIImage(systemName: "gearshape.fill"), for: .normal)
                node.gearBtn.tintColor = .white
                node.gearBtn.backgroundColor = UIColor.white.withAlphaComponent(0.22)
                node.gearBtn.layer.cornerRadius = 16
                node.gearBtn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleBtnHover(_:))))
                node.gearBtn.addAction(UIAction { [weak self] _ in
                    self?.toggleSettings()
                }, for: .touchUpInside)
                node.rootView.addSubview(node.gearBtn)

                let sp = PrimarySettingsPanelView(frame: node.screenWrap.frame)
                sp.alpha = 0
                sp.isHidden = true
                sp.onAction = { [weak self] act in self?.handleSettingsAction(act) }
                sp.onCameraDim = { [weak self] v in self?.appState.cameraDim = v; self?.syncFromState() }
                sp.onVRIPD = { [weak self] v in self?.appState.vrIPD = v; self?.layoutEyes() }
                sp.onVRScale = { [weak self] v in self?.appState.vrScale = v }
                sp.onVRCurve = { [weak self] v in self?.appState.vrCurve = v; self?.layoutEyes() }
                sp.onVRCamZoom = { [weak self] v in self?.appState.vrCameraZoom = v; self?.layoutEyes() }
                sp.sync(from: appState)
                node.settingsPanel = sp
                node.rootView.addSubview(sp)

                let kbW = min(node.baseWidth * 0.88, 820)
                let kbH: CGFloat = 300
                let kb = GlassKeyboardView(frame: CGRect(x: (node.baseWidth - kbW) * 0.5, y: barY + 46, width: kbW, height: kbH))
                kb.alpha = 0
                kb.isHidden = true
                kb.onType = { [weak self] ch in self?.sendTextToActiveWeb(ch) }
                kb.onBackspace = { [weak self] in self?.sendBackspaceToActiveWeb() }
                kb.onSubmit = { [weak self] in self?.sendSubmitToActiveWeb() }
                kb.onDismiss = { [weak self] in
                    self?.appState.keyboardVisible = false
                    self?.syncFromState()
                }
                node.keyboardView = kb
                node.rootView.addSubview(kb)
            }

            switch model.kind {
            case .web(let urlStr, let isPortrait):
                let wv = makeWebView(frame: node.screenWrap.bounds, isPortrait: isPortrait)
                if let url = URL(string: urlStr) { wv.load(URLRequest(url: url)) }
                node.webView = wv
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
                        PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { avAsset, _, _ in
                            guard let avAsset = avAsset else { return }
                            DispatchQueue.main.async {
                                let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
                                let layer = AVPlayerLayer(player: player)
                                layer.videoGravity = .resizeAspectFill
                                layer.frame = node.screenWrap.bounds
                                node.screenWrap.layer.addSublayer(layer)
                                node.player = player
                                node.playerLayer = layer
                                player.play()
                            }
                        }
                    } else {
                        let iv = UIImageView(frame: node.screenWrap.bounds)
                        iv.contentMode = .scaleAspectFill
                        iv.clipsToBounds = true
                        node.imageView = iv
                        node.screenWrap.addSubview(iv)

                        let opts = PHImageRequestOptions()
                        opts.isNetworkAccessAllowed = true
                        opts.deliveryMode = .highQualityFormat
                        PHImageManager.default().requestImage(
                            for: asset,
                            targetSize: CGSize(width: 1440, height: 1440),
                            contentMode: .aspectFill,
                            options: opts
                        ) { img, _ in
                            DispatchQueue.main.async { iv.image = img }
                        }
                    }
                }
            }

            placeNodeInFront(node)
            return node
        }

        // MARK: - Gestures (Drag, Pinch, Bluetooth Mouse Hover)
        @objc private func handleDragPill(_ gr: UIPanGestureRecognizer) {
            guard let idStr = gr.view?.accessibilityIdentifier, let id = UUID(uuidString: idStr), let node = nodes[id] else { return }
            let delta = gr.translation(in: leftStage)
            gr.setTranslation(.zero, in: leftStage)
            appState.activeWindowId = id
            node.lastCorners.removeAll()
            node.isLocked = false

            if appState.envMode == .black {
                node.blackOffset.x += delta.x
                node.blackOffset.y += delta.y
            } else {
                let speed: Float = 0.0028
                node.worldPos += node.rightVec * Float(delta.x) * speed
                node.worldPos -= node.upVec * Float(delta.y) * speed
            }
        }

        @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
            guard let idStr = gr.view?.accessibilityIdentifier, let id = UUID(uuidString: idStr), let node = nodes[id] else { return }
            if gr.state == .changed {
                node.userScale = max(0.55, min(2.0, node.userScale * gr.scale))
                gr.scale = 1.0
                node.lastCorners.removeAll()
                node.isLocked = false
            }
        }

        @objc private func handlePillHover(_ gr: UIHoverGestureRecognizer) {
            guard let idStr = gr.view?.accessibilityIdentifier, let id = UUID(uuidString: idStr), let node = nodes[id] else { return }
            UIView.animate(withDuration: 0.12) {
                node.dragPill.backgroundColor = (gr.state == .began || gr.state == .changed)
                    ? UIColor.systemCyan
                    : UIColor.white.withAlphaComponent(0.75)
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
            cfg.userContentController.add(self, name: "spatialFS")
            cfg.userContentController.add(self, name: "spatialKeyboard")

            let wv = WKWebView(frame: frame, configuration: cfg)
            wv.navigationDelegate = self
            wv.isOpaque = false
            wv.backgroundColor = .black
            wv.scrollView.backgroundColor = .black
            if isPortrait {
                wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
            }
            return wv
        }

        private func placeNodeInFront(_ node: SpatialWindowNode) {
            node.blackOffset = .zero
            if let cam = arView.session.currentFrame?.camera.transform {
                let forward = -simd_normalize(SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z))
                let origin = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
                // visionOS-style upright window: world-up + yaw only, ignores phone roll/orientation.
                let worldUp = SIMD3<Float>(0, 1, 0)
                let flat = SIMD3<Float>(forward.x, 0, forward.z)
                let yawFwd = simd_length(flat) > 0.1 ? simd_normalize(flat) : SIMD3<Float>(0, 0, -1)
                let right = simd_normalize(simd_cross(yawFwd, worldUp))
                let up = worldUp

                let offset = node.model.isPrimary ? SIMD3<Float>(0, 0, 0) : (right * 0.42 + up * 0.05)
                node.worldPos = origin + forward * 1.65 + offset
                node.rightVec = right
                node.upVec = up
                node.lastCorners.removeAll()

                var m = matrix_identity_float4x4
                m.columns.3 = SIMD4<Float>(node.worldPos.x, node.worldPos.y, node.worldPos.z, 1)
                let anc = ARAnchor(name: node.model.id.uuidString, transform: m)
                node.anchor = anc
                arView.session.add(anchor: anc)
            } else {
                node.worldPos = SIMD3<Float>(0, 0, -1.65)
                node.rightVec = SIMD3<Float>(1, 0, 0)
                node.upVec = SIMD3<Float>(0, 1, 0)
            }
        }

        private func recenterAll() {
            headTracker.recenter()
            for node in nodes.values {
                if let old = node.anchor { arView.session.remove(anchor: old) }
                node.lastCorners.removeAll()
                node.isLocked = false
                placeNodeInFront(node)
            }
        }

        // MARK: - PC Share QR scan
        private func startPCScan() {
            appState.showSettings = false
            if appState.envMode == .black {
                envBeforeScan = .black
                appState.envMode = .ar // camera must run to see the QR
            }
            syncFromState()
            isScanningQR = true
            leftStage.isHidden = true
            scanOverlay.isHidden = false
        }

        @objc private func cancelPCScan() {
            guard isScanningQR else { return }
            isScanningQR = false
            leftStage.isHidden = false
            scanOverlay.isHidden = true
            if let env = envBeforeScan {
                envBeforeScan = nil
                appState.envMode = env
                syncFromState()
            }
        }

        /// Accepts only sppc://<host>:<port>?k=<alnum token> from SpatialPocketPC; any other QR is ignored.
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

        private func toggleSettings() {
            appState.showSettings.toggle()
            if let p = nodes.values.first(where: { $0.model.isPrimary }) {
                updatePrimarySettingsVisibility(p)
                p.settingsPanel?.sync(from: appState)
            }
        }

        private func updatePrimarySettingsVisibility(_ node: SpatialWindowNode) {
            guard let sp = node.settingsPanel else { return }
            let show = appState.showSettings
            if show && sp.isHidden {
                sp.isHidden = false
                sp.alpha = 0
                UIView.animate(withDuration: 0.26) { sp.alpha = 1 }
            } else if !show && !sp.isHidden {
                UIView.animate(withDuration: 0.22, animations: { sp.alpha = 0 }) { _ in sp.isHidden = true }
            }
        }

        private func toggleKeyboard() {
            appState.keyboardVisible.toggle()
            if let p = nodes.values.first(where: { $0.model.isPrimary }) {
                updateKeyboardVisibility(p)
            }
        }

        private func updateKeyboardVisibility(_ node: SpatialWindowNode) {
            guard let kb = node.keyboardView else { return }
            let show = appState.keyboardVisible
            if show && kb.isHidden {
                kb.isHidden = false
                kb.alpha = 0
                UIView.animate(withDuration: 0.22) { kb.alpha = 1 }
            } else if !show && !kb.isHidden {
                UIView.animate(withDuration: 0.18, animations: { kb.alpha = 0 }) { _ in kb.isHidden = true }
            }
        }

        private func handleSettingsAction(_ action: String) {
            switch action {
            case "done": appState.showSettings = false; syncFromState()
            case "youtube": appState.openYouTube()
            case "instagram": appState.openInstagram()
            case "gallery": appState.openGallery()
            case "web": appState.openDuckDuckGo()
            case "pc_share": startPCScan()
            case "toggle_env":
                appState.envMode = (appState.envMode == .ar) ? .black : .ar
                syncFromState()
            case "toggle_vr":
                appState.isVRMode.toggle()
                syncFromState()
            case "keyboard": toggleKeyboard()
            case "recenter": recenterAll()
            default: break
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "spatialFS", let state = message.body as? String {
                // Grow the window that actually went fullscreen (YouTube, Web, any page), not only the primary.
                if let p = nodes.values.first(where: { $0.webView != nil && $0.webView === message.webView }) {
                    p.isVideoFullscreenExpanded = (state == "enter")
                    p.lastCorners.removeAll()
                }
            } else if message.name == "spatialKeyboard", let dict = message.body as? [String: Any] {
                if let p = nodes.values.first(where: { $0.model.isPrimary }) {
                    if let val = dict["value"] as? String { p.keyboardView?.setPreviewText(val) }
                    appState.keyboardVisible = true
                    updateKeyboardVisibility(p)
                }
            }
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
                if let p = self.nodes.values.first(where: { $0.model.isPrimary }) {
                    p.settingsPanel?.sync(from: self.appState)
                }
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
            guard let active = nodes.values.first(where: { $0.model.id == appState.activeWindowId }) ?? nodes.values.first(where: { $0.model.isPrimary }) else { return }

            let maxY: CGFloat = appState.keyboardVisible ? (active.screenHeight + 360) : (active.screenHeight + 56)
            let lx = CGFloat(pad.leftThumbstick.xAxis.value)
            let ly = CGFloat(pad.leftThumbstick.yAxis.value)
            if abs(lx) > 0.12 || abs(ly) > 0.12 {
                cursorWinPt.x = max(0, min(active.baseWidth, cursorWinPt.x + lx * 14.0))
                cursorWinPt.y = max(0, min(maxY, cursorWinPt.y - ly * 14.0))
            }

            let ry = CGFloat(pad.rightThumbstick.yAxis.value)
            if abs(ry) > 0.18, !appState.showSettings, let wv = active.webView {
                wv.evaluateJavaScript("window.scrollBy(0, \(Int(-ry * 22)));", completionHandler: nil)
            }

            let now = CACurrentMediaTime()
            if now - lastButtonTime > 0.24 {
                if pad.buttonY.isPressed {
                    lastButtonTime = now
                    toggleSettings()
                } else if pad.buttonX.isPressed {
                    lastButtonTime = now
                    toggleKeyboard()
                } else if pad.buttonMenu.isPressed {
                    lastButtonTime = now
                    recenterAll()
                } else if pad.buttonB.isPressed {
                    lastButtonTime = now
                    if isScanningQR { cancelPCScan() }
                    else if appState.showSettings { appState.showSettings = false; syncFromState() }
                    else if appState.keyboardVisible { appState.keyboardVisible = false; syncFromState() }
                    else if active.isVideoFullscreenExpanded { active.webView?.evaluateJavaScript("document.exitFullscreen()", completionHandler: nil) }
                    else { active.webView?.goBack() }
                } else if pad.buttonA.isPressed {
                    lastButtonTime = now
                    performPS4Click(on: active)
                }
            }

            let ptInLeft = active.rootView.layer.convert(cursorWinPt, to: leftEye.layer)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorDot.center = ptInLeft
            CATransaction.commit()
        }

        private func performPS4Click(on node: SpatialWindowNode) {
            let pt = cursorWinPt
            if let kb = node.keyboardView, !kb.isHidden, kb.frame.contains(pt) {
                let kpt = kb.convert(pt, from: node.rootView)
                kb.pressAt(localPoint: kpt)
                return
            }
            if node.model.isPrimary && node.gearBtn.frame.insetBy(dx: -8, dy: -8).contains(pt) {
                toggleSettings()
                return
            }
            if node.closeBtn.frame.insetBy(dx: -8, dy: -8).contains(pt) {
                appState.closeWindow(node.model.id)
                return
            }
            if appState.showSettings, let sp = node.settingsPanel, !sp.isHidden {
                let spt = sp.convert(pt, from: node.rootView)
                sp.pressAt(localPoint: spt)
                return
            }
            if let wv = node.webView, node.screenWrap.frame.contains(pt) {
                let js = "var el=document.elementFromPoint(\(pt.x),\(pt.y)); if(el){ el.focus && el.focus(); el.click(); }"
                wv.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        @objc private func onTick() {
            guard containerView != nil else { return }
            let isBlack = (appState.envMode == .black)
            if isBlack { headTracker.update() }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            let eyeW = leftStage.bounds.width
            let eyeH = leftStage.bounds.height

            // Per-tick, not per-node: one frame read, one inverse, real device orientation (landscapeLeft/Right/portrait).
            let curFrame = isBlack ? nil : arView.session.currentFrame
            let curCamInv = curFrame.map { simd_inverse($0.camera.transform) }
            let orient = containerView?.window?.windowScene?.interfaceOrientation ?? .landscapeRight
            let vp = CGSize(width: eyeW, height: eyeH)

            for node in nodes.values {
                let scaleFactor: CGFloat = (appState.isVRMode ? appState.vrScale : 1.0)
                    * node.userScale
                    * (node.isVideoFullscreenExpanded ? 1.48 : 1.0)

                if isBlack {
                    let yawOffset = CGFloat(-headTracker.deltaYaw) * eyeW * 1.15
                    let pitchOffset = CGFloat(headTracker.deltaPitch) * eyeH * 1.15
                    let s = min(eyeW / 1180.0, eyeH / 720.0) * scaleFactor
                    let cx = eyeW * 0.5 + yawOffset + node.blackOffset.x - (node.baseWidth * s * 0.5)
                    let cy = eyeH * 0.44 + pitchOffset + node.blackOffset.y - (node.screenHeight * s * 0.5)

                    var t = CATransform3DIdentity
                    t = CATransform3DTranslate(t, cx, cy, 0)
                    t = CATransform3DScale(t, s, s, 1)
                    node.rootView.layer.transform = t
                } else {
                    guard let frame = curFrame, let camInv = curCamInv else { continue }

                    let hw = node.physicalWidth * 0.5 * Float(scaleFactor)
                    let hh = hw * Float(node.screenHeight / max(node.baseWidth, 1))
                    let r = node.rightVec * hw
                    let u = node.upVec * hh
                    let c = node.worldPos

                    let corners3D: [SIMD3<Float>] = [
                        c - r + u, // top-left
                        c + r + u, // top-right
                        c + r - u, // bottom-right
                        c - r - u  // bottom-left
                    ]

                    // Behind-camera guard on ALL 4 corners
                    var anyBehind = false
                    for p in corners3D {
                        let cp = camInv * SIMD4<Float>(p.x, p.y, p.z, 1)
                        if cp.z > -0.15 { anyBehind = true; break }
                    }
                    if anyBehind {
                        node.rootView.isHidden = true
                        continue
                    }
                    node.rootView.isHidden = false

                    let dst = corners3D.map {
                        frame.camera.projectPoint($0, orientation: orient, viewportSize: vp)
                    }

                    // Hysteresis deadband (0.75pt / 2.2pt) on max corner movement
                    if node.lastCorners.count == 4 {
                        var maxD: CGFloat = 0
                        for i in 0..<4 {
                            let d = hypot(dst[i].x - node.lastCorners[i].x, dst[i].y - node.lastCorners[i].y)
                            if d > maxD { maxD = d }
                        }
                        let thresh: CGFloat = node.isLocked ? 2.2 : 0.75
                        if maxD < thresh {
                            node.isLocked = true
                            continue
                        }
                    }
                    node.isLocked = false
                    node.lastCorners = dst

                    if let mat = HomographySolver.computeTransform(width: node.baseWidth, height: node.screenHeight, dst: dst) {
                        node.rootView.layer.transform = mat
                    }
                }
            }

            CATransaction.commit()
            pollPS4()
        }
    }
}