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

        let fX = Float(-cur.m31), fY = Float(-cur.m32), fZ = Float(-cur.m33)
        let refFX = Float(-r.m31), refFY = Float(-r.m32), refFZ = Float(-r.m33)
        let refRX = Float(r.m11), refRY = Float(r.m12), refRZ = Float(r.m13)
        let refUX = Float(r.m21), refUY = Float(r.m22), refUZ = Float(r.m23)

        let dotF = fX * refFX + fY * refFY + fZ * refFZ
        let dotR = fX * refRX + fY * refRY + fZ * refRZ
        let dotU = fX * refUX + fY * refUY + fZ * refUZ

        deltaYaw = atan2(dotR, max(0.001, abs(dotF)))
        deltaPitch = atan2(dotU, max(0.001, sqrt(dotF * dotF + dotR * dotR)))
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

// MARK: - Optical dual-lens black cutout overlay for VR mode
final class VRLensOverlayView: UIView {
    private let maskLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        maskLayer.fillRule = .evenOdd
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(rect: bounds)
        let halfW = bounds.width * 0.5
        let leftLens = UIBezierPath(roundedRect: CGRect(x: 8, y: 10, width: halfW - 16, height: bounds.height - 20), cornerRadius: 56)
        let rightLens = UIBezierPath(roundedRect: CGRect(x: halfW + 8, y: 10, width: halfW - 16, height: bounds.height - 20), cornerRadius: 56)
        path.append(leftLens)
        path.append(rightLens)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.path = path.cgPath
        CATransaction.commit()
    }
}

// MARK: - Pure UIKit Settings Panel (100% Touch + PS4 clickable)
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
        title.text = "SpatialPocket Settings"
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
         makePillButton(title: "Web", actionId: "web")].forEach { row1.addArrangedSubview($0) }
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
        let hit = hitTest(pt, with: nil)
        if let btn = hit as? UIButton {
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

// MARK: - Spatial Window Node (ONE real window — zero duplicates)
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
    var settingsPanel: PrimarySettingsPanelView?
    var keyboardView: GlassKeyboardView?

    var baseWidth: CGFloat = 960
    var screenHeight: CGFloat = 540
    var isVideoFullscreenExpanded = false

    var anchor: ARAnchor?
    var worldPos = SIMD3<Float>(0, 0, -1.65)
    var lastCorners: [CGPoint] = []
    var isLocked = false

    init(model: SpatialWindowModel) {
        self.model = model
    }
}

// MARK: - Main AR / Black / VR Engine (Pure CAReplicatorLayer Live Copy!)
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
        private let replicator = CAReplicatorLayer()
        private let leftEye = UIView()
        private let arView = ARView(frame: .zero)
        private let leftDimView = UIView()
        private let leftGlowFloor = SoftWhiteFloorGlowView()
        private let leftStage = UIView()
        private let vrLensOverlay = VRLensOverlayView()

        private let headTracker = HeadRotationTracker()
        private var displayLink: CADisplayLink?
        private var nodes: [UUID: SpatialWindowNode] = [:]

        // PS4 cursor moves freely across entire rootView (screen + settings + bar + 3D keyboard)
        private let cursorDot = UIView()
        private var cursorWinPt = CGPoint(x: 480, y: 270)
        private var ps4Controller: GCController?
        private var lastButtonTime: TimeInterval = 0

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

          var st = document.createElement('style');
          st.textContent = 'html.sp-fs ytd-app, html.sp-fs #player-container-outer { position:fixed!important; inset:0!important; z-index:99999!important; background:#000!important; } html.sp-fs video { width:100vw!important; height:100vh!important; object-fit:contain!important; }';
          document.head.appendChild(st);

          document.addEventListener('click', function(e){
            var fsBtn = e.target.closest && e.target.closest('.ytp-fullscreen-button, [aria-label*="Full screen" i], [aria-label*="fullscreen" i]');
            if (fsBtn) {
              e.preventDefault(); e.stopPropagation();
              var isFs = document.documentElement.classList.toggle('sp-fs');
              window.webkit.messageHandlers.spatialFS.postMessage(isFs ? 'enter' : 'exit');
            }
          }, true);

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

            // Single GPU replicator duplicates Left Eye -> Right Eye (ZERO second apps/audio!)
            replicator.frame = host.bounds
            replicator.instanceCount = 1
            host.layer.addSublayer(replicator)

            leftEye.backgroundColor = .black
            leftEye.clipsToBounds = true
            host.addSubview(leftEye)
            replicator.addSublayer(leftEye.layer)

            arView.session.delegate = self
            arView.automaticallyConfigureSession = false
            arView.environment.background = .cameraFeed()
            leftEye.addSubview(arView)

            leftDimView.backgroundColor = .black
            leftDimView.isUserInteractionEnabled = false
            leftEye.addSubview(leftDimView)

            leftGlowFloor.alpha = 0
            leftEye.addSubview(leftGlowFloor)

            leftStage.backgroundColor = .clear
            leftEye.addSubview(leftStage)

            // VR optical lens cutout overlay on top of both eyes
            vrLensOverlay.isHidden = true
            host.addSubview(vrLensOverlay)

            // PS4 cursor dot inside leftEye (so replicator automatically copies it to right eye too!)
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

        private func layoutEyes() {
            guard let host = containerView else { return }
            let bounds = host.bounds
            let vr = appState.isVRMode

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            replicator.frame = bounds
            vrLensOverlay.frame = bounds

            if vr {
                let halfW = bounds.width * 0.5
                leftEye.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
                replicator.instanceCount = 2
                replicator.instanceTransform = CATransform3DMakeTranslation(halfW + appState.vrIPD, 0, 0)
                vrLensOverlay.isHidden = false

                // Wider camera FOV in VR mode
                let z = max(0.55, min(1.0, appState.vrCameraZoom))
                arView.frame = leftEye.bounds
                arView.transform = CGAffineTransform(scaleX: z, y: z)
            } else {
                leftEye.frame = bounds
                replicator.instanceCount = 1
                replicator.instanceTransform = CATransform3DIdentity
                vrLensOverlay.isHidden = true

                arView.transform = .identity
                arView.frame = leftEye.bounds
            }

            leftDimView.frame = leftEye.bounds
            leftStage.frame = leftEye.bounds

            let glowW = leftEye.bounds.width * 0.85
            let glowH: CGFloat = vr ? 130 : 210
            leftGlowFloor.frame = CGRect(x: (leftEye.bounds.width - glowW) * 0.5, y: leftEye.bounds.height - glowH - 10, width: glowW, height: glowH)

            CATransaction.commit()
        }

        func syncFromState() {
            guard containerView != nil else { return }
            layoutEyes()

            let isBlack = (appState.envMode == .black)
            if isBlack {
                arView.session.pause()
                headTracker.start()
                arView.isHidden = true
                leftGlowFloor.alpha = 1
            } else {
                headTracker.stop()
                arView.isHidden = false
                leftGlowFloor.alpha = 0
                if arView.session.configuration == nil { startAR() }
            }

            leftDimView.alpha = isBlack ? 0 : CGFloat(appState.cameraDim)

            let currentIds = Set(appState.windows.map { $0.id })
            for (id, node) in nodes where !currentIds.contains(id) {
                node.player?.pause()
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
            case .gallery:
                node.baseWidth = 960
                node.screenHeight = 540
            case .localMedia(_, _, let aspect):
                let safeAspect = max(0.35, min(2.8, aspect))
                if safeAspect < 1.0 {
                    node.screenHeight = 760
                    node.baseWidth = round(node.screenHeight * safeAspect)
                } else {
                    node.baseWidth = 960
                    node.screenHeight = round(node.baseWidth / safeAspect)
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
            node.rootView.addSubview(node.dragPill)

            node.closeBtn.frame = CGRect(x: node.dragPill.frame.minX - 48, y: barY, width: 32, height: 32)
            node.closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
            node.closeBtn.tintColor = .white
            node.closeBtn.backgroundColor = UIColor.white.withAlphaComponent(0.18)
            node.closeBtn.layer.cornerRadius = 16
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
                sp.onVRCurve = { [weak self] v in self?.appState.vrCurve = v }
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

        private func makeWebView(frame: CGRect, isPortrait: Bool) -> WKWebView {
            let cfg = WKWebViewConfiguration()
            cfg.allowsInlineMediaPlayback = true
            cfg.mediaTypesRequiringUserActionForPlayback = []
            cfg.preferences.isElementFullscreenEnabled = false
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
            if let cam = arView.session.currentFrame?.camera.transform {
                let forward = -SIMD3<Float>(cam.columns.2.x, cam.columns.2.y, cam.columns.2.z)
                let origin = SIMD3<Float>(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
                let offset = node.model.isPrimary ? SIMD3<Float>(0, 0, 0) : SIMD3<Float>(0.42, 0.05, 0.1)
                node.worldPos = origin + simd_normalize(forward) * 1.65 + offset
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
            for node in nodes.values {
                if let old = node.anchor { arView.session.remove(anchor: old) }
                node.lastCorners.removeAll()
                placeNodeInFront(node)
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
                UIView.animate(withDuration: 0.22, animations: { sp.alpha = 0 }) { _ in
                    sp.isHidden = true
                }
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
                UIView.animate(withDuration: 0.18, animations: { kb.alpha = 0 }) { _ in
                    kb.isHidden = true
                }
            }
        }

        private func handleSettingsAction(_ action: String) {
            switch action {
            case "done": appState.showSettings = false; syncFromState()
            case "youtube": appState.openYouTube()
            case "instagram": appState.openInstagram()
            case "gallery": appState.openGallery()
            case "web": appState.openDuckDuckGo()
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

        // MARK: - WKScriptMessageHandler
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "spatialFS", let state = message.body as? String {
                if let p = nodes.values.first(where: { $0.model.isPrimary }) {
                    p.isVideoFullscreenExpanded = (state == "enter")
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

        // MARK: - PS4 Controller Support (Unclamped cursor reaches 3D Keyboard & Settings!)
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

            // Allow cursor to travel across FULL rootView height (screen + controls + 3D keyboard!)
            let maxY: CGFloat = appState.keyboardVisible ? (active.screenHeight + 360) : (active.screenHeight + 56)
            let lx = CGFloat(pad.leftThumbstick.xAxis.value)
            let ly = CGFloat(pad.leftThumbstick.yAxis.value)
            if abs(lx) > 0.12 || abs(ly) > 0.12 {
                cursorWinPt.x = max(0, min(active.baseWidth, cursorWinPt.x + lx * 14.0))
                cursorWinPt.y = max(0, min(maxY, cursorWinPt.y - ly * 14.0))
            }

            // Right stick scroll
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
                    if appState.showSettings { appState.showSettings = false; syncFromState() }
                    else if appState.keyboardVisible { appState.keyboardVisible = false; syncFromState() }
                    else { active.webView?.goBack() }
                } else if pad.buttonA.isPressed {
                    lastButtonTime = now
                    performPS4Click(on: active)
                }
            }

            // Place cursor dot in leftEye screen coordinates (automatically replicated to right eye!)
            let ptInLeft = active.rootView.layer.convert(cursorWinPt, to: leftEye.layer)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorDot.center = ptInLeft
            CATransaction.commit()
        }

        private func performPS4Click(on node: SpatialWindowNode) {
            let pt = cursorWinPt

            // 1. Check 3D Floating Keyboard first
            if let kb = node.keyboardView, !kb.isHidden, kb.frame.contains(pt) {
                let kpt = kb.convert(pt, from: node.rootView)
                kb.pressAt(localPoint: kpt)
                return
            }

            // 2. Check Gear / Close buttons under the window
            if node.model.isPrimary && node.gearBtn.frame.insetBy(dx: -8, dy: -8).contains(pt) {
                toggleSettings()
                return
            }
            if node.closeBtn.frame.insetBy(dx: -8, dy: -8).contains(pt) {
                appState.closeWindow(node.model.id)
                return
            }

            // 3. Check Settings Panel (blocks clicks from reaching underlying YouTube!)
            if appState.showSettings, let sp = node.settingsPanel, !sp.isHidden {
                let spt = sp.convert(pt, from: node.rootView)
                sp.pressAt(localPoint: spt)
                return
            }

            // 4. Otherwise click inside WKWebView
            if let wv = node.webView, node.screenWrap.frame.contains(pt) {
                let x = pt.x / max(wv.bounds.width, 1) * wv.bounds.width
                let y = pt.y / max(wv.bounds.height, 1) * wv.bounds.height
                let js = "var el=document.elementFromPoint(\(x),\(y)); if(el){ el.focus && el.focus(); el.click(); }"
                wv.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        // MARK: - 60fps Projection Loop
        @objc private func onTick() {
            guard containerView != nil else { return }
            let isBlack = (appState.envMode == .black)
            if isBlack { headTracker.update() }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            let eyeW = leftStage.bounds.width
            let eyeH = leftStage.bounds.height

            for node in nodes.values {
                let scaleFactor: CGFloat = (appState.isVRMode ? appState.vrScale : 1.0) * (node.isVideoFullscreenExpanded ? 1.48 : 1.0)

                if isBlack {
                    let yawOffset = CGFloat(-headTracker.deltaYaw) * eyeW * 1.15
                    let pitchOffset = CGFloat(headTracker.deltaPitch) * eyeH * 1.15
                    let s = min(eyeW / 1180.0, eyeH / 720.0) * scaleFactor
                    let cx = eyeW * 0.5 + yawOffset - (node.baseWidth * s * 0.5)
                    let cy = eyeH * 0.44 + pitchOffset - (node.screenHeight * s * 0.5)

                    var t = CATransform3DIdentity
                    t = CATransform3DTranslate(t, cx, cy, 0)
                    t = CATransform3DScale(t, s, s, 1)
                    node.rootView.layer.transform = t
                } else {
                    guard let frame = arView.session.currentFrame else { continue }
                    let camInv = simd_inverse(frame.camera.transform)
                    let wp = node.anchor.map { SIMD3<Float>($0.transform.columns.3.x, $0.transform.columns.3.y, $0.transform.columns.3.z) } ?? node.worldPos
                    let camPt = camInv * SIMD4<Float>(wp.x, wp.y, wp.z, 1)

                    // Behind-camera guard
                    if camPt.z > -0.15 {
                        node.rootView.isHidden = true
                        continue
                    }
                    node.rootView.isHidden = false

                    let proj = frame.camera.projectPoint(wp, orientation: .landscapeRight, viewportSize: CGSize(width: eyeW, height: eyeH))
                    let dist = max(0.65, -camPt.z)
                    let s = CGFloat(min(1.3, max(0.32, 1.35 / dist))) * scaleFactor

                    // Deadband hysteresis (0.75pt / 2.2pt)
                    let center = CGPoint(x: proj.x - node.baseWidth * s * 0.5, y: proj.y - node.screenHeight * s * 0.5)
                    if let prev = node.lastCorners.first {
                        let d = hypot(center.x - prev.x, center.y - prev.y)
                        let thresh: CGFloat = node.isLocked ? 2.2 : 0.75
                        if d < thresh {
                            node.isLocked = true
                            continue
                        }
                    }
                    node.isLocked = false
                    node.lastCorners = [center]

                    var t = CATransform3DIdentity
                    t = CATransform3DTranslate(t, center.x, center.y, 0)
                    t = CATransform3DScale(t, s, s, 1)
                    node.rootView.layer.transform = t
                }
            }

            CATransaction.commit()
            pollPS4()
        }
    }
}