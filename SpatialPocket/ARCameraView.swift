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

    init(camera: ARCamera, orientation: UIInterfaceOrientation, size: CGSize) {
        self.camera = camera
        self.orientation = orientation
        self.size = size
        let t = camera.transform.columns.3
        origin = SIMD3<Float>(t.x, t.y, t.z)
        worldToCamera = simd_inverse(camera.transform)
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

// MARK: - Pure UIKit Settings Panel (100% Touch + PS4 + Mouse clickable)
final class PrimarySettingsPanelView: UIView {
    var onAction: ((String) -> Void)?
    var onCameraDim: ((Float) -> Void)?
    var onVRIPD: ((CGFloat) -> Void)?
    var onVRScale: ((CGFloat) -> Void)?
    var onVRCurve: ((CGFloat) -> Void)?
    var onVRCamZoom: ((CGFloat) -> Void)?
    var onScreenCurve: ((CGFloat) -> Void)?

    private let envBtn = UIButton(type: .custom)
    private let vrBtn = UIButton(type: .custom)
    private let ps4Badge = UILabel()
    private let dimSlider = UISlider()
    private let ipdSlider = UISlider()
    private let sizeSlider = UISlider()
    private let curveSlider = UISlider()
    private let camZoomSlider = UISlider()
    private let screenCurveSlider = UISlider()

    private let dimValue = UILabel()
    private let ipdValue = UILabel()
    private let sizeValue = UILabel()
    private let curveValue = UILabel()
    private let camZoomValue = UILabel()
    private let screenCurveValue = UILabel()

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
         makePillButton(title: "Spotify", actionId: "spotify"),
         makePillButton(title: "Gemini", actionId: "gemini"),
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

        // Side by side, so every control stays on the panel: the PS4 cursor can't scroll it.
        let looks = UIStackView(arrangedSubviews: [
            makeSliderRow(label: "Camera Brightness", slider: dimSlider, valueLabel: dimValue, min: 0, max: 0.95, tag: 1),
            makeSliderRow(label: "Screen Curve", slider: screenCurveSlider, valueLabel: screenCurveValue, min: 0, max: 1, tag: 6)
        ])
        looks.axis = .horizontal
        looks.spacing = 10
        looks.distribution = .fillEqually
        stack.addArrangedSubview(looks)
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
        screenCurveSlider.value = Float(state.screenCurve)
        screenCurveValue.text = "\(Int((state.screenCurve * 100).rounded()))%"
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
        case 6: screenCurveValue.text = "\(Int((sender.value * 100).rounded()))%"; onScreenCurve?(CGFloat(sender.value))
        default: break
        }
    }

    @discardableResult
    func pressAt(localPoint pt: CGPoint) -> Bool {
        if let btn = hitTest(pt, with: nil) as? UIButton {
            btn.sendActions(for: .touchUpInside)
            return true
        }
        for s in [dimSlider, screenCurveSlider, ipdSlider, sizeSlider, curveSlider, camZoomSlider] {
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
        private var isInBackground = false
        private var nodes: [UUID: SpatialWindowNode] = [:]
        private var primaryNode: SpatialWindowNode? { nodes.values.first(where: { $0.model.isPrimary }) }

        // One Settings panel and one keyboard: they move to whichever window is primary.
        private let settingsPanel = PrimarySettingsPanelView(frame: CGRect(x: 0, y: 0, width: 960, height: 540))
        private let keyboard = GlassKeyboardView(frame: CGRect(x: 0, y: 0, width: 820, height: 300))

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
            cursorDot.layer.shadowPath = UIBezierPath(ovalIn: cursorDot.bounds).cgPath
            cursorDot.isUserInteractionEnabled = false
            cursorDot.isHidden = true
            leftEye.addSubview(cursorDot)

            setupPrimaryChrome()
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

        private func setupPrimaryChrome() {
            settingsPanel.alpha = 0
            settingsPanel.isHidden = true
            settingsPanel.onAction = { [weak self] act in self?.handleSettingsAction(act) }
            settingsPanel.onCameraDim = { [weak self] v in self?.appState.cameraDim = v; self?.syncFromState() }
            settingsPanel.onVRIPD = { [weak self] v in self?.appState.vrIPD = v; self?.layoutEyes() }
            settingsPanel.onVRScale = { [weak self] v in self?.appState.vrScale = v }
            settingsPanel.onVRCurve = { [weak self] v in self?.appState.vrCurve = v; self?.layoutEyes() }
            settingsPanel.onVRCamZoom = { [weak self] v in self?.appState.vrCameraZoom = v }
            settingsPanel.onScreenCurve = { [weak self] v in
                guard let self = self else { return }
                self.appState.screenCurve = v
                for node in self.nodes.values { node.applyCurve(v, keyboardFrame: self.keyboardFrame(on: node)) }
            }

            keyboard.alpha = 0
            keyboard.isHidden = true
            keyboard.onType = { [weak self] ch in self?.sendTextToActiveWeb(ch) }
            keyboard.onBackspace = { [weak self] in self?.sendBackspaceToActiveWeb() }
            keyboard.onSubmit = { [weak self] in self?.sendSubmitToActiveWeb() }
            keyboard.onDismiss = { [weak self] in
                self?.appState.keyboardVisible = false
                self?.syncFromState()
            }
        }

        /// Hands Gear, Settings and the keyboard to the primary window without touching either window's content.
        private func attachPrimaryChrome() {
            for node in nodes.values {
                node.gearBtn.isHidden = !node.model.isPrimary
                node.homeBtn.isHidden = node.model.isPrimary
            }
            guard let node = primaryNode, settingsPanel.superview !== node.rootView else { return }

            // Any window can be primary now, so narrow or short ones get a panel wider than themselves.
            let w = max(node.baseWidth, 760)
            let h = max(540, min(node.screenHeight, 600))
            settingsPanel.frame = CGRect(x: (node.baseWidth - w) * 0.5, y: min((node.screenHeight - h) * 0.5, node.screenHeight - h), width: w, height: h)
            if !appState.showSettings {
                settingsPanel.alpha = 0
                settingsPanel.isHidden = true
            }
            node.rootView.addSubview(settingsPanel)

            keyboard.frame = CGRect(x: (node.baseWidth - 820) * 0.5, y: node.screenHeight + 58, width: 820, height: 300)
            node.rootView.addSubview(keyboard)
            refreshShadows()
        }

        private func keyboardFrame(on node: SpatialWindowNode) -> CGRect? {
            node.model.isPrimary && appState.keyboardVisible ? keyboard.frame : nil
        }

        private func refreshShadows() {
            for node in nodes.values { node.updateShadow(keyboardFrame: keyboardFrame(on: node)) }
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

            // The camera always fills the eye. It used to be rendered 1/zoom larger and scaled back down to this exact
            // size, so the zoom slider changed nothing on screen and only cost up to 2.8x the pixels in VR.
            arView.frame = leftEye.bounds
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
                if !isInBackground { headTracker.start() }
                arView.isHidden = true
                leftGlowFloor.alpha = 1
                drag = nil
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
                if drag?.id == id { drag = nil }
                if let anc = node.anchor { arView.session.remove(anchor: anc) }
                node.teardown()
                nodes.removeValue(forKey: id)
            }

            for model in appState.windows where nodes[model.id] == nil {
                let node = buildNode(for: model)
                nodes[model.id] = node
                leftStage.addSubview(node.rootView)
            }

            attachPrimaryChrome()
            settingsPanel.sync(from: appState)
            updateSettingsVisibility()
            updateKeyboardVisibility()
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
            node.screenWrap.backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.06, alpha: 1)
            node.rootView.addSubview(node.screenWrap)
            node.installSurfaceLayers()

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
            node.dragPill.layer.shadowColor = UIColor.systemCyan.cgColor // wall-snap glow, off until snapped
            node.dragPill.layer.shadowRadius = 10
            node.dragPill.layer.shadowOpacity = 0
            node.dragPill.layer.shadowOffset = .zero
            node.dragPill.layer.shadowPath = UIBezierPath(roundedRect: node.dragPill.bounds, cornerRadius: 4).cgPath
            node.rootView.addSubview(node.dragPill)
            node.applyCurve(appState.screenCurve, keyboardFrame: nil)

            // Hit area around drag pill for smooth dragging
            let dragHandle = UIView(frame: CGRect(x: node.dragPill.frame.minX - 16, y: barY - 6, width: pillW + 32, height: 44))
            dragHandle.backgroundColor = .clear
            dragHandle.accessibilityIdentifier = model.id.uuidString
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDragPill(_:)))
            dragHandle.addGestureRecognizer(pan)
            dragHandle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handlePillHover(_:))))
            node.rootView.addSubview(dragHandle)

            // Resize arc outside the bottom-right corner
            let handle = CornerResizeHandle(corner: CGPoint(x: node.baseWidth, y: node.screenHeight), cornerRadius: SpatialWindowNode.cornerRadius)
            handle.accessibilityIdentifier = model.id.uuidString
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:))))
            handle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleResizeHover(_:))))
            node.rootView.addSubview(handle)

            // Tilt strips just outside the left/right edges; the thin line inside shows only while used or hovered
            for x in [CGFloat(-40), node.baseWidth + 4] {
                let strip = UIView(frame: CGRect(x: x, y: node.screenHeight * 0.16, width: 36, height: node.screenHeight * 0.62))
                strip.accessibilityIdentifier = model.id.uuidString
                strip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleTilt(_:))))
                strip.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleTiltHover(_:))))
                let line = UIView(frame: CGRect(x: 15.5, y: strip.bounds.midY - 50, width: 5, height: 100))
                line.backgroundColor = .systemCyan
                line.layer.cornerRadius = 2.5
                line.alpha = 0
                line.isUserInteractionEnabled = false
                strip.addSubview(line)
                node.rootView.addSubview(strip)
            }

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

            // Gear on the primary window, Home on the others, in the same spot; attachPrimaryChrome shows the right one.
            for (btn, icon) in [(node.gearBtn, "gearshape.fill"), (node.homeBtn, "house.fill")] {
                btn.frame = CGRect(x: node.closeBtn.frame.minX - 40, y: barY, width: 32, height: 32)
                btn.setImage(UIImage(systemName: icon), for: .normal)
                btn.tintColor = .white
                btn.backgroundColor = UIColor.white.withAlphaComponent(0.22)
                btn.layer.cornerRadius = 16
                btn.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleBtnHover(_:))))
                node.rootView.addSubview(btn)
            }
            node.gearBtn.addAction(UIAction { [weak self] _ in self?.toggleSettings() }, for: .touchUpInside)
            node.homeBtn.addAction(UIAction { [weak self] _ in self?.appState.promoteToPrimary(model.id) }, for: .touchUpInside)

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
                        node.photoRequest = PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { [weak self, weak node] avAsset, _, _ in
                            guard let avAsset = avAsset else { return }
                            DispatchQueue.main.async {
                                // Closed while loading: don't start a player nobody can stop.
                                guard let self = self, let node = node, self.nodes[node.model.id] === node else { return }
                                let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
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
                        ) { [weak iv] img, _ in
                            DispatchQueue.main.async { iv?.image = img }
                        }
                    }
                }
            }

            placeNodeInFront(node)
            return node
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
                updatePillGlow(node, dragging: false)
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
                node.invalidate()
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
                tiltsPitch = abs(delta.y) > abs(delta.x)
                showTiltLine(gr.view, true)
            case .changed:
                break
            default:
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
            node.invalidate()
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
            node.blackYaw = 0
            node.blackPitch = 0
            node.yaw = 0
            node.pitch = 0
            node.goal = nil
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

                var m = matrix_identity_float4x4
                m.columns.3 = SIMD4<Float>(node.worldPos.x, node.worldPos.y, node.worldPos.z, 1)
                let anc = ARAnchor(name: node.model.id.uuidString, transform: m)
                node.anchor = anc
                arView.session.add(anchor: anc)
            } else {
                node.worldPos = SIMD3<Float>(0, 0, -1.65)
            }
        }

        private func recenterAll() {
            headTracker.recenter()
            drag = nil
            for node in nodes.values {
                if let old = node.anchor { arView.session.remove(anchor: old) }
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

        private func toggleSettings() {
            appState.showSettings.toggle()
            settingsPanel.sync(from: appState)
            updateSettingsVisibility()
        }

        private func updateSettingsVisibility() {
            let sp = settingsPanel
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
            updateKeyboardVisibility()
        }

        private func updateKeyboardVisibility() {
            let kb = keyboard
            let show = appState.keyboardVisible
            if show && kb.isHidden {
                kb.isHidden = false
                kb.alpha = 0
                refreshShadows()
                UIView.animate(withDuration: 0.22) { kb.alpha = 1 }
            } else if !show && !kb.isHidden {
                UIView.animate(withDuration: 0.18, animations: { kb.alpha = 0 }) { [weak self] _ in
                    kb.isHidden = true
                    self?.refreshShadows()
                }
            }
        }

        private func handleSettingsAction(_ action: String) {
            switch action {
            case "done": appState.showSettings = false; syncFromState()
            case "youtube":
                // Go to the window already on YouTube; otherwise open a new one rather than replace what's playing.
                if let n = nodes.values.first(where: { $0.webView?.url?.host?.hasSuffix("youtube.com") == true }) {
                    appState.focus(n.model.id)
                } else {
                    appState.openWeb("https://www.youtube.com", title: "YouTube")
                }
            case "instagram": appState.openWeb("https://www.instagram.com", title: "Instagram", isPortrait: true)
            case "spotify": appState.openWeb("https://open.spotify.com", title: "Spotify")
            case "gemini": appState.openWeb("https://gemini.google.com", title: "Gemini")
            case "gallery": appState.openGallery()
            case "web": appState.openWeb("https://duckduckgo.com", title: "Web")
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
                windowNode(showing: message.webView)?.isVideoFullscreenExpanded = (state == "enter")
            } else if message.name == "spatialKeyboard", let dict = message.body as? [String: Any] {
                if let n = windowNode(showing: message.webView) { activate(n) } // type into the window that asked
                if let val = dict["value"] as? String { keyboard.setPreviewText(val) }
                appState.keyboardVisible = true
                updateKeyboardVisibility()
            }
        }

        /// A new page starts windowed, even if the old one was left in fullscreen.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            windowNode(showing: webView)?.isVideoFullscreenExpanded = false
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
                self.settingsPanel.sync(from: self.appState)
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
            // Settings and the keyboard hang on the primary window, so the cursor goes there while either is open.
            let onPrimary = appState.showSettings || appState.keyboardVisible
            guard let active = (onPrimary ? nil : appState.activeWindowId.flatMap { nodes[$0] }) ?? primaryNode else { return }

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
            guard abs(ptInLeft.x - cursorDot.center.x) > 0.05 || abs(ptInLeft.y - cursorDot.center.y) > 0.05 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorDot.center = ptInLeft
            CATransaction.commit()
        }

        /// Everything the PS4 cursor may reach, in the window's own coordinates.
        private func cursorBounds(on node: SpatialWindowNode) -> CGRect {
            var area = CGRect(x: 0, y: 0, width: node.baseWidth, height: node.screenHeight + 56).union(node.gearBtn.frame)
            if node.model.isPrimary {
                if appState.showSettings { area = area.union(settingsPanel.frame) }
                if appState.keyboardVisible { area = area.union(keyboard.frame) }
            }
            return area
        }

        private func performPS4Click(on node: SpatialWindowNode) {
            let pt = cursorWinPt
            if node.model.isPrimary, !keyboard.isHidden, keyboard.frame.contains(pt) {
                keyboard.pressAt(localPoint: keyboard.convert(pt, from: node.rootView))
                return
            }
            if node.gearBtn.frame.insetBy(dx: -4, dy: -8).contains(pt) { // Gear and Home share this spot
                if node.model.isPrimary { toggleSettings() } else { appState.promoteToPrimary(node.model.id) }
                return
            }
            if node.closeBtn.frame.insetBy(dx: -8, dy: -8).contains(pt) {
                appState.closeWindow(node.model.id)
                return
            }
            if appState.showSettings, node.model.isPrimary {
                settingsPanel.pressAt(localPoint: settingsPanel.convert(pt, from: node.rootView))
                return
            }
            if let wv = node.webView, node.screenWrap.frame.contains(pt) {
                let js = "var el=document.elementFromPoint(\(pt.x),\(pt.y)); if(el){ el.focus && el.focus(); el.click(); }"
                wv.evaluateJavaScript(js, completionHandler: nil)
            }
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
            var view: CameraView?
            if isBlack {
                headTracker.update()
            } else if let frame = arView.session.currentFrame {
                let orientation = containerView?.window?.windowScene?.interfaceOrientation ?? .landscapeRight
                let v = CameraView(camera: frame.camera, orientation: orientation, size: eye)
                updateDrag(v, now: now)
                view = v
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            for node in nodes.values {
                let expandTarget: CGFloat = node.isVideoFullscreenExpanded ? 1.48 : 1.0
                let expanding = abs(expandTarget - node.expand) > 0.002
                node.expand = expanding ? node.expand + (expandTarget - node.expand) * 0.22 : expandTarget
                let scale: CGFloat = (appState.isVRMode ? appState.vrScale : 1.0) * node.userScale * node.expand
                let moving = expanding || node.goal != nil

                let quad: ScreenQuad
                if isBlack {
                    let s = min(eye.width / 1180.0, eye.height / 720.0) * scale
                    let center = CGPoint(
                        x: eye.width * 0.5 - CGFloat(headTracker.deltaYaw) * eye.width * 1.15 + node.blackOffset.x,
                        y: eye.height * 0.44 + CGFloat(headTracker.deltaPitch) * eye.height * 1.15 + node.blackOffset.y
                    )
                    quad = node.blackQuad(center: center, scale: s)
                } else {
                    guard let view = view else { continue }
                    node.stepTowardGoal(now: now, held: drag?.id == node.model.id)
                    let halfW = node.physicalWidth * 0.5 * Float(scale)
                    let halfH = halfW * Float(node.screenHeight / max(node.baseWidth, 1))
                    guard let q = view.project(center: node.worldPos, basis: node.basis, halfWidth: halfW, halfHeight: halfH) else {
                        if !node.rootView.isHidden { node.rootView.isHidden = true }
                        continue
                    }
                    quad = q
                }
                if node.rootView.isHidden { node.rootView.isHidden = false }

                // Hysteresis deadband (0.75pt / 2.2pt) on max corner movement: no homography, no layer write.
                // Black mode has no camera noise to hide, so it only skips frames that are truly unchanged.
                if !moving, let last = node.lastQuad {
                    let limit: CGFloat = isBlack ? 0.05 : (node.isLocked ? 2.2 : 0.75)
                    if quad.maxDelta(to: last) < limit {
                        node.isLocked = true
                        continue
                    }
                }
                node.isLocked = false
                node.lastQuad = quad
                if let m = HomographySolver.computeTransform(width: node.baseWidth, height: node.screenHeight, quad: quad) {
                    node.rootView.layer.transform = m
                }
            }

            CATransaction.commit()
        }
    }
}

/// CADisplayLink keeps its target alive; this stands in for the engine and ends the link once the engine is gone.
private final class DisplayLinkProxy: NSObject {
    private let tick: () -> Bool
    init(tick: @escaping () -> Bool) { self.tick = tick }
    @objc func fire(_ link: CADisplayLink) { if !tick() { link.invalidate() } }
}
