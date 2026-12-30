import SwiftUI
import UIKit
import ARKit
import SceneKit
import WebKit
import Vision
import simd

final class CornerArcResizeHandle: UIView {
    private let arcLayer = CAShapeLayer()
    private var isHighlighted = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        arcLayer.fillColor = UIColor.clear.cgColor
        arcLayer.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
        arcLayer.lineWidth = 4.0
        arcLayer.lineCap = .round
        layer.addSublayer(arcLayer)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        let center = CGPoint(x: bounds.width - 24, y: bounds.height - 24)
        path.addArc(withCenter: center, radius: 22, startAngle: 0.08, endAngle: (.pi / 2) - 0.08, clockwise: true)
        arcLayer.path = path.cgPath
        arcLayer.frame = bounds
    }

    func setHighlighted(_ active: Bool) {
        guard isHighlighted != active else { return }
        isHighlighted = active
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        arcLayer.strokeColor = active
            ? UIColor.systemCyan.withAlphaComponent(0.98).cgColor
            : UIColor.white.withAlphaComponent(0.55).cgColor
        arcLayer.lineWidth = active ? 6.0 : 4.0
        CATransaction.commit()
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            setHighlighted(true)
        default:
            setHighlighted(false)
        }
    }
}

final class SpatialWindowNode: NSObject, WKNavigationDelegate, WKUIDelegate {
    let id: UUID
    let container: UIView
    let topBar: UIView
    let titleLabel: UILabel
    let closeButton: UIButton
    let resizeHandle: CornerArcResizeHandle
    let webView: WKWebView

    var anchor: ARAnchor?
    var scale: CGFloat = 1.0
    var lastCorners: [CGPoint] = []
    var lastNavigationToken: Int = -1
    var isSelected: Bool = false {
        didSet { updateBorderStyle() }
    }

    var onNavigationState: ((UUID, Bool, Bool, Bool, String?) -> Void)?
    var onClose: ((UUID) -> Void)?

    static let baseWidth: CGFloat = 580
    static let topBarHeight: CGFloat = 30
    static let baseHeight: CGFloat = 358

    init(item: SpatialWindowItem) {
        self.id = item.id
        self.container = UIView(frame: CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.baseHeight))
        self.topBar = UIView(frame: CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.topBarHeight))
        self.titleLabel = UILabel()
        self.closeButton = UIButton(type: .system)
        self.resizeHandle = CornerArcResizeHandle(frame: CGRect(x: Self.baseWidth - 52, y: Self.baseHeight - 52, width: 52, height: 52))

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.isElementFullscreenEnabled = true

        self.webView = WKWebView(
            frame: CGRect(x: 0, y: Self.topBarHeight, width: Self.baseWidth, height: Self.baseHeight - Self.topBarHeight),
            configuration: config
        )

        super.init()

        container.backgroundColor = UIColor(white: 0.07, alpha: 0.96)
        container.clipsToBounds = true
        container.layer.anchorPoint = .zero
        container.layer.position = .zero
        container.bounds = CGRect(x: 0, y: 0, width: Self.baseWidth, height: Self.baseHeight)
        container.layer.cornerRadius = 24
        container.layer.minificationFilter = .trilinear
        container.layer.magnificationFilter = .trilinear
        container.layer.contentsScale = UIScreen.main.scale
        container.isHidden = true

        topBar.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        topBar.isUserInteractionEnabled = true

        let grabPill = UIView(frame: CGRect(x: (Self.baseWidth - 54) * 0.5, y: 12, width: 54, height: 5))
        grabPill.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        grabPill.layer.cornerRadius = 2.5
        grabPill.isUserInteractionEnabled = false
        topBar.addSubview(grabPill)

        titleLabel.text = item.title
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        titleLabel.frame = CGRect(x: 16, y: 0, width: 220, height: Self.topBarHeight)
        topBar.addSubview(titleLabel)

        let imgConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: imgConfig), for: .normal)
        closeButton.tintColor = UIColor.white.withAlphaComponent(0.75)
        closeButton.frame = CGRect(x: Self.baseWidth - 36, y: 2, width: 26, height: 26)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        topBar.addSubview(closeButton)

        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = self
        webView.uiDelegate = self

        container.addSubview(webView)
        container.addSubview(topBar)
        container.addSubview(resizeHandle)

        updateBorderStyle()
    }

    private func updateBorderStyle() {
        container.layer.borderWidth = isSelected ? 1.8 : 1.0
        container.layer.borderColor = isSelected
            ? UIColor.systemCyan.withAlphaComponent(0.72).cgColor
            : UIColor.white.withAlphaComponent(0.32).cgColor
    }

    @objc private func closeTapped() {
        onClose?(id)
    }

    func loadIfNeeded(item: SpatialWindowItem) {
        titleLabel.text = item.title
        if item.navigationToken != lastNavigationToken {
            lastNavigationToken = item.navigationToken
            if let url = URL(string: item.urlString) {
                webView.load(URLRequest(url: url))
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onNavigationState?(id, true, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onNavigationState?(id, false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onNavigationState?(id, false, webView.canGoBack, webView.canGoForward, webView.url?.absoluteString)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

final class SpatialAREngineView: UIView, ARSessionDelegate, UIGestureRecognizerDelegate {
    private let arView = ARSCNView(frame: .zero)
    private let dimOverlay = UIView(frame: .zero)
    private let cinemaGradient = CAGradientLayer()

    private var nodes: [UUID: SpatialWindowNode] = [:]
    private var orderedIDs: [UUID] = []
    private var activeID: UUID?

    private var displayLink: CADisplayLink?
    private var isPinned: Bool = true
    private var isScanningQR: Bool = false
    private var sessionStarted = false
    private var lastRecenterTrigger: Int = 0
    private var lastBackTrigger: Int = 0
    private var lastForwardTrigger: Int = 0
    private var lastReloadTrigger: Int = 0

    private let baseScreenWidthMeters: Float = 0.92
    private let deadbandPoints: CGFloat = 0.45

    private var resizeStartScale: CGFloat = 1.0
    private var dragStartTransform: simd_float4x4 = matrix_identity_float4x4

    private let qrQueue = DispatchQueue(label: "com.alaa.spatialpocket.qr", qos: .userInitiated)
    private var isProcessingQR = false
    private var qrFrameCounter = 0

    var onNavigationState: ((UUID, Bool, Bool, Bool, String?) -> Void)?
    var onCloseWindow: ((UUID) -> Void)?
    var onSelectWindow: ((UUID) -> Void)?
    var onQRCodeScanned: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true

        arView.backgroundColor = .black
        arView.clipsToBounds = true
        arView.autoenablesDefaultLighting = false
        arView.automaticallyUpdatesLighting = false
        arView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.session.delegate = self
        addSubview(arView)

        dimOverlay.backgroundColor = .clear
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cinemaGradient.type = .radial
        cinemaGradient.colors = [
            UIColor(red: 0.08, green: 0.09, blue: 0.22, alpha: 0.92).cgColor,
            UIColor(red: 0.02, green: 0.02, blue: 0.06, alpha: 0.98).cgColor
        ]
        cinemaGradient.startPoint = CGPoint(x: 0.5, y: 0.45)
        cinemaGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        cinemaGradient.isHidden = true
        dimOverlay.layer.addSublayer(cinemaGradient)
        addSubview(dimOverlay)

        startDisplayLink()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopDisplayLink()
        arView.session.pause()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        arView.frame = bounds
        dimOverlay.frame = bounds
        cinemaGradient.frame = dimOverlay.bounds

        if !sessionStarted && bounds.width > 10 && bounds.height > 10 {
            startARSession()
        }
    }

    private func startARSession() {
        guard ARWorldTrackingConfiguration.isSupported else { return }
        sessionStarted = true

        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        config.isLightEstimationEnabled = false
        config.isAutoFocusEnabled = true

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }

        if let bestFormat = ARWorldTrackingConfiguration.supportedVideoFormats.max(by: {
            if $0.framesPerSecond != $1.framesPerSecond {
                return $0.framesPerSecond < $1.framesPerSecond
            }
            return ($0.imageResolution.width * $0.imageResolution.height) < ($1.imageResolution.width * $1.imageResolution.height)
        }) {
            config.videoFormat = bestFormat
        }

        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    private func startDisplayLink() {
        stopDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(syncAllWindows))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func apply(state: AppState) {
        self.isPinned = state.isPinned
        self.isScanningQR = state.isScanningQR
        self.activeID = state.activeWindowID

        switch state.environmentMode {
        case .ar:
            cinemaGradient.isHidden = true
            dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(CGFloat(state.immersionDim))
        case .black:
            cinemaGradient.isHidden = true
            dimOverlay.backgroundColor = isScanningQR ? .clear : .black
        case .cinema:
            dimOverlay.backgroundColor = .clear
            cinemaGradient.isHidden = isScanningQR
            cinemaGradient.frame = dimOverlay.bounds
        }

        let incomingIDs = Set(state.windows.map(\.id))

        for (id, node) in nodes where !incomingIDs.contains(id) {
            if let anchor = node.anchor {
                arView.session.remove(anchor: anchor)
            }
            node.container.removeFromSuperview()
            nodes.removeValue(forKey: id)
        }

        orderedIDs = state.windows.map(\.id)

        for (index, item) in state.windows.enumerated() {
            let node: SpatialWindowNode
            if let existing = nodes[item.id] {
                node = existing
            } else {
                node = SpatialWindowNode(item: item)
                node.onNavigationState = { [weak self] id, loading, back, fwd, url in
                    self?.onNavigationState?(id, loading, back, fwd, url)
                }
                node.onClose = { [weak self] id in
                    self?.onCloseWindow?(id)
                }

                let panDrag = UIPanGestureRecognizer(target: self, action: #selector(handleWindowDrag(_:)))
                panDrag.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                node.topBar.addGestureRecognizer(panDrag)

                let panResize = UIPanGestureRecognizer(target: self, action: #selector(handleCornerResize(_:)))
                panResize.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                node.resizeHandle.addGestureRecognizer(panResize)

                let tapSelect = UITapGestureRecognizer(target: self, action: #selector(handleWindowTap(_:)))
                tapSelect.cancelsTouchesInView = false
                tapSelect.delegate = self
                node.container.addGestureRecognizer(tapSelect)

                addSubview(node.container)
                nodes[item.id] = node

                placeAnchorIfReady(for: node, slotIndex: index)
            }

            node.isSelected = (item.id == state.activeWindowID)
            node.loadIfNeeded(item: item)
        }

        if let activeID = activeID, let activeNode = nodes[activeID] {
            bringSubviewToFront(activeNode.container)
        }

        if state.recenterTrigger != lastRecenterTrigger {
            lastRecenterTrigger = state.recenterTrigger
            recenterAllWindows()
        }

        if let activeID = activeID, let activeNode = nodes[activeID] {
            if state.backTrigger != lastBackTrigger {
                lastBackTrigger = state.backTrigger
                if activeNode.webView.canGoBack { activeNode.webView.goBack() }
            }
            if state.forwardTrigger != lastForwardTrigger {
                lastForwardTrigger = state.forwardTrigger
                if activeNode.webView.canGoForward { activeNode.webView.goForward() }
            }
            if state.reloadTrigger != lastReloadTrigger {
                lastReloadTrigger = state.reloadTrigger
                activeNode.webView.reload()
            }
        }
    }

    private func focusWindow(id: UUID) {
        activeID = id
        for (nid, node) in nodes {
            node.isSelected = (nid == id)
        }
        if let node = nodes[id] {
            bringSubviewToFront(node.container)
        }
        onSelectWindow?(id)
    }

    private func nodeFor(subview: UIView?) -> SpatialWindowNode? {
        guard let v = subview else { return nil }
        return nodes.values.first { $0.container === v || $0.topBar === v || $0.resizeHandle === v }
    }

    @objc private func handleWindowTap(_ gesture: UITapGestureRecognizer) {
        if let node = nodeFor(subview: gesture.view) {
            focusWindow(id: node.id)
        }
    }

    @objc private func handleCornerResize(_ gesture: UIPanGestureRecognizer) {
        guard let node = nodeFor(subview: gesture.view) else { return }
        switch gesture.state {
        case .began:
            focusWindow(id: node.id)
            resizeStartScale = node.scale
            node.resizeHandle.setHighlighted(true)
        case .changed:
            let translation = gesture.translation(in: self)
            let delta = (translation.x + translation.y) / 260.0
            let nextScale = min(max(resizeStartScale + delta, 0.52), 2.25)
            node.scale = nextScale
            node.lastCorners.removeAll()
        default:
            node.resizeHandle.setHighlighted(false)
        }
    }

    @objc private func handleWindowDrag(_ gesture: UIPanGestureRecognizer) {
        guard let node = nodeFor(subview: gesture.view),
              let frame = arView.session.currentFrame else { return }
        switch gesture.state {
        case .began:
            focusWindow(id: node.id)
            dragStartTransform = node.anchor?.transform ?? frame.camera.transform
        case .changed:
            let t = gesture.translation(in: self)
            let camRight = SIMD3<Float>(frame.camera.transform.columns.0.x, frame.camera.transform.columns.0.y, frame.camera.transform.columns.0.z)
            let camUp = SIMD3<Float>(frame.camera.transform.columns.1.x, frame.camera.transform.columns.1.y, frame.camera.transform.columns.1.z)
            let scaleFactor: Float = 0.0022
            let offset = camRight * Float(t.x) * scaleFactor - camUp * Float(t.y) * scaleFactor

            var nextTransform = dragStartTransform
            nextTransform.columns.3.x += offset.x
            nextTransform.columns.3.y += offset.y
            nextTransform.columns.3.z += offset.z

            if let old = node.anchor {
                arView.session.remove(anchor: old)
            }
            let newAnchor = ARAnchor(name: "SpatialWindow-\(node.id.uuidString)", transform: nextTransform)
            arView.session.add(anchor: newAnchor)
            node.anchor = newAnchor
            node.lastCorners.removeAll()
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    private func anchorTransform(slotIndex: Int, relativeTo cam: simd_float4x4) -> simd_float4x4 {
        let offsets: [(Float, Float, Float, Float)] = [
            (0.0,   0.0,  -1.25,  0.0),
            (0.98,  0.0,  -1.15, -0.34),
            (-0.98, 0.0,  -1.15,  0.34),
            (0.0,   0.62, -1.20,  0.0)
        ]
        let (ox, oy, oz, yaw) = offsets[min(slotIndex, offsets.count - 1)]

        var translation = matrix_identity_float4x4
        translation.columns.3 = SIMD4<Float>(ox, oy, oz, 1.0)

        let cosY = cos(yaw)
        let sinY = sin(yaw)
        var rotation = matrix_identity_float4x4
        rotation.columns.0 = SIMD4<Float>(cosY, 0, -sinY, 0)
        rotation.columns.2 = SIMD4<Float>(sinY, 0, cosY, 0)

        return simd_mul(cam, simd_mul(translation, rotation))
    }

    private func placeAnchorIfReady(for node: SpatialWindowNode, slotIndex: Int) {
        guard let frame = arView.session.currentFrame else { return }
        if let old = node.anchor {
            arView.session.remove(anchor: old)
        }
        let target = anchorTransform(slotIndex: slotIndex, relativeTo: frame.camera.transform)
        let anchor = ARAnchor(name: "SpatialWindow-\(node.id.uuidString)", transform: target)
        arView.session.add(anchor: anchor)
        node.anchor = anchor
        node.lastCorners.removeAll()
    }

    private func recenterAllWindows() {
        for (idx, id) in orderedIDs.enumerated() {
            if let node = nodes[id] {
                placeAnchorIfReady(for: node, slotIndex: idx)
            }
        }
    }

    private func scanQRCode(in pixelBuffer: CVPixelBuffer) {
        qrFrameCounter &+= 1
        guard qrFrameCounter % 4 == 0, !isProcessingQR else { return }
        isProcessingQR = true

        qrQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.isProcessingQR = false }

            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
            do {
                try handler.perform([request])
                guard let results = request.results else { return }
                for obs in results {
                    if let payload = obs.payloadStringValue,
                       (payload.hasPrefix("http://") || payload.hasPrefix("https://")) {
                        DispatchQueue.main.async {
                            if self.isScanningQR {
                                self.isScanningQR = false
                                self.onQRCodeScanned?(payload)
                            }
                        }
                        break
                    }
                }
            } catch {
                return
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if isScanningQR {
            scanQRCode(in: frame.capturedImage)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            for (idx, id) in self.orderedIDs.enumerated() {
                if let node = self.nodes[id], node.anchor == nil {
                    self.placeAnchorIfReady(for: node, slotIndex: idx)
                }
            }
        }
    }

    @objc private func syncAllWindows() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        if isScanningQR {
            for node in nodes.values where !node.container.isHidden {
                node.container.isHidden = true
            }
            return
        }

        guard let frame = arView.session.currentFrame else {
            for node in nodes.values where !node.container.isHidden {
                node.container.isHidden = true
            }
            return
        }

        if !isPinned {
            let count = max(orderedIDs.count, 1)
            for (idx, id) in orderedIDs.enumerated() {
                guard let node = nodes[id] else { continue }
                let maxW = count == 1 ? min(bounds.width * 0.90, 560) : min(bounds.width * 0.45, 380)
                let w = maxW * min(node.scale, 1.35)
                let h = w * (SpatialWindowNode.baseHeight / SpatialWindowNode.baseWidth)
                let sx = w / SpatialWindowNode.baseWidth
                let sy = h / SpatialWindowNode.baseHeight
                let col = CGFloat(idx % 2)
                let row = CGFloat(idx / 2)
                let tx = count == 1
                    ? (bounds.width - w) * 0.5
                    : (bounds.width * 0.5) + (col == 0 ? -w - 8 : 8)
                let ty = (bounds.height - h) * 0.42 + (row * (h + 12))

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                node.container.isHidden = false
                node.container.layer.transform = CATransform3DConcat(
                    CATransform3DMakeScale(sx, sy, 1),
                    CATransform3DMakeTranslation(tx, ty, 0)
                )
                CATransaction.commit()
            }
            return
        }

        let viewFromWorld = simd_inverse(frame.camera.transform)

        for node in nodes.values {
            guard let anchor = node.anchor else {
                node.container.isHidden = true
                continue
            }

            let halfW = baseScreenWidthMeters * 0.5 * Float(node.scale)
            let halfH = halfW * Float(SpatialWindowNode.baseHeight / SpatialWindowNode.baseWidth)
            let localCorners: [SIMD4<Float>] = [
                SIMD4<Float>(-halfW,  halfH, 0, 1),
                SIMD4<Float>( halfW,  halfH, 0, 1),
                SIMD4<Float>( halfW, -halfH, 0, 1),
                SIMD4<Float>(-halfW, -halfH, 0, 1)
            ]

            let worldFromAnchor = anchor.transform
            var screenCorners: [CGPoint] = []
            screenCorners.reserveCapacity(4)
            var valid = true

            for lc in localCorners {
                let worldPt = simd_mul(worldFromAnchor, lc)
                let camPt = simd_mul(viewFromWorld, worldPt)
                if camPt.z >= -0.05 { valid = false; break }
                let p = arView.projectPoint(SCNVector3(worldPt.x, worldPt.y, worldPt.z))
                if !p.x.isFinite || !p.y.isFinite || abs(p.x) > Float(bounds.width * 4) || abs(p.y) > Float(bounds.height * 4) {
                    valid = false
                    break
                }
                screenCorners.append(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
            }

            guard valid, screenCorners.count == 4 else {
                node.container.isHidden = true
                continue
            }

            if node.lastCorners.count == 4 {
                let maxDelta = zip(node.lastCorners, screenCorners)
                    .map { hypot($0.x - $1.x, $0.y - $1.y) }
                    .max() ?? 999
                if maxDelta < deadbandPoints {
                    if node.container.isHidden { node.container.isHidden = false }
                    continue
                }
            }

            guard let transform = computePerspectiveTransform(
                srcSize: CGSize(width: SpatialWindowNode.baseWidth, height: SpatialWindowNode.baseHeight),
                dst: screenCorners
            ), isValidTransform(transform) else {
                node.container.isHidden = true
                continue
            }

            node.lastCorners = screenCorners
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            node.container.isHidden = false
            node.container.layer.transform = transform
            CATransaction.commit()
        }
    }

    private func isValidTransform(_ t: CATransform3D) -> Bool {
        let vals: [CGFloat] = [
            t.m11, t.m12, t.m13, t.m14,
            t.m21, t.m22, t.m23, t.m24,
            t.m31, t.m32, t.m33, t.m34,
            t.m41, t.m42, t.m43, t.m44
        ]
        return vals.allSatisfy { $0.isFinite }
    }

    private func computePerspectiveTransform(srcSize: CGSize, dst: [CGPoint]) -> CATransform3D? {
        guard dst.count == 4 else { return nil }
        let src: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: srcSize.width, y: 0),
            CGPoint(x: srcSize.width, y: srcSize.height),
            CGPoint(x: 0, y: srcSize.height)
        ]

        var a = Array(repeating: Array(repeating: 0.0, count: 8), count: 8)
        var b = Array(repeating: 0.0, count: 8)

        for i in 0..<4 {
            let x = Double(src[i].x)
            let y = Double(src[i].y)
            let u = Double(dst[i].x)
            let v = Double(dst[i].y)

            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            b[2 * i] = u
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            b[2 * i + 1] = v
        }

        guard let h = solve8x8(a, b) else { return nil }

        var t = CATransform3DIdentity
        t.m11 = CGFloat(h[0]); t.m21 = CGFloat(h[1]); t.m41 = CGFloat(h[2])
        t.m12 = CGFloat(h[3]); t.m22 = CGFloat(h[4]); t.m42 = CGFloat(h[5])
        t.m14 = CGFloat(h[6]); t.m24 = CGFloat(h[7]); t.m44 = 1.0
        return t
    }

    private func solve8x8(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs
        let n = 8

        for i in 0..<n {
            var pivot = i
            for r in (i + 1)..<n {
                if abs(a[r][i]) > abs(a[pivot][i]) { pivot = r }
            }
            if abs(a[pivot][i]) < 1e-10 { return nil }
            a.swapAt(i, pivot)
            b.swapAt(i, pivot)

            let div = a[i][i]
            for c in i..<n { a[i][c] /= div }
            b[i] /= div

            for r in 0..<n where r != i {
                let factor = a[r][i]
                for c in i..<n { a[r][c] -= factor * a[i][c] }
                b[r] -= factor * b[i]
            }
        }
        return b
    }
}

struct SpatialARView: UIViewRepresentable {
    @ObservedObject var appState: AppState

    func makeUIView(context: Context) -> SpatialAREngineView {
        let view = SpatialAREngineView(frame: UIScreen.main.bounds)
        view.onNavigationState = { id, isLoading, canBack, canForward, urlStr in
            DispatchQueue.main.async {
                appState.updateNavigationState(id: id, isLoading: isLoading, canBack: canBack, canForward: canForward, urlStr: urlStr)
            }
        }
        view.onCloseWindow = { id in
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.closeWindow(id: id)
                }
            }
        }
        view.onSelectWindow = { id in
            DispatchQueue.main.async {
                appState.selectWindow(id: id)
            }
        }
        view.onQRCodeScanned = { payload in
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    appState.handleScannedQR(payload)
                }
            }
        }
        view.apply(state: appState)
        return view
    }

    func updateUIView(_ uiView: SpatialAREngineView, context: Context) {
        uiView.apply(state: appState)
    }
}