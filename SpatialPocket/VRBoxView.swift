import SwiftUI
import UIKit
import WebKit
import CoreMotion

final class VRBoxControllerView: UIView, WKNavigationDelegate {
    private let leftContainer = UIView()
    private let rightContainer = UIView()
    private let leftWeb: WKWebView
    private let rightWeb: WKWebView
    private let divider = UIView()
    private let leftReticle = UIView()
    private let rightReticle = UIView()

    private let motionManager = CMMotionManager()
    private var baseAttitude: CMAttitude?
    private var displayLink: CADisplayLink?
    private var syncTimer: Timer?

    private var lastURL: String = ""
    private var currentIPD: CGFloat = 0
    private var currentZoom: CGFloat = 1.0
    private var lastRecenter: Int = 0

    override init(frame: CGRect) {
        func makeConfig(muted: Bool) -> WKWebViewConfiguration {
            let c = WKWebViewConfiguration()
            c.allowsInlineMediaPlayback = true
            c.mediaTypesRequiringUserActionForPlayback = []
            c.allowsPictureInPictureMediaPlayback = true
            c.defaultWebpagePreferences.preferredContentMode = .desktop
            c.preferences.isElementFullscreenEnabled = true
            let ucc = WKUserContentController()
            ucc.addUserScript(WKUserScript(source: SpatialFullscreenJS.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            if muted {
                let muteJS = """
                setInterval(function() {
                    document.querySelectorAll('video,audio').forEach(function(m) { m.muted = true; });
                }, 400);
                """
                ucc.addUserScript(WKUserScript(source: muteJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
            }
            c.userContentController = ucc
            return c
        }

        self.leftWeb = WKWebView(frame: .zero, configuration: makeConfig(muted: false))
        self.rightWeb = WKWebView(frame: .zero, configuration: makeConfig(muted: true))
        super.init(frame: frame)

        backgroundColor = .black
        clipsToBounds = true

        leftContainer.backgroundColor = .black
        leftContainer.clipsToBounds = true
        rightContainer.backgroundColor = .black
        rightContainer.clipsToBounds = true

        leftWeb.layer.cornerRadius = 18
        leftWeb.clipsToBounds = true
        leftWeb.navigationDelegate = self
        leftWeb.scrollView.contentInsetAdjustmentBehavior = .never

        rightWeb.layer.cornerRadius = 18
        rightWeb.clipsToBounds = true
        rightWeb.isUserInteractionEnabled = false
        rightWeb.scrollView.contentInsetAdjustmentBehavior = .never

        leftContainer.addSubview(leftWeb)
        rightContainer.addSubview(rightWeb)
        addSubview(leftContainer)
        addSubview(rightContainer)

        divider.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        addSubview(divider)

        for r in [leftReticle, rightReticle] {
            r.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            r.layer.cornerRadius = 2.5
            r.isUserInteractionEnabled = false
            addSubview(r)
        }

        startGyro()
        startTimers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        syncTimer?.invalidate()
        motionManager.stopDeviceMotionUpdates()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let halfW = bounds.width * 0.5
        leftContainer.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
        rightContainer.frame = CGRect(x: halfW, y: 0, width: halfW, height: bounds.height)
        divider.frame = CGRect(x: halfW - 0.5, y: 0, width: 1, height: bounds.height)
        leftReticle.frame = CGRect(x: halfW * 0.5 - 2.5, y: bounds.midY - 2.5, width: 5, height: 5)
        rightReticle.frame = CGRect(x: halfW + halfW * 0.5 - 2.5, y: bounds.midY - 2.5, width: 5, height: 5)
        updateEyeTransforms(yaw: 0, pitch: 0)
    }

    private func startGyro() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    private func startTimers() {
        let link = CADisplayLink(target: self, selector: #selector(tickHeadTracking))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link

        syncTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.syncRightEyeWithLeft()
        }
    }

    func apply(urlString: String, ipd: Double, zoom: Double, recenterTrigger: Int) {
        self.currentIPD = CGFloat(ipd)
        self.currentZoom = CGFloat(zoom)

        if recenterTrigger != lastRecenter {
            lastRecenter = recenterTrigger
            baseAttitude = motionManager.deviceMotion?.attitude.copy() as? CMAttitude
        }

        if urlString != lastURL, let url = URL(string: urlString) {
            lastURL = urlString
            leftWeb.load(URLRequest(url: url))
            rightWeb.load(URLRequest(url: url))
        }
    }

    @objc private func tickHeadTracking() {
        var yaw: CGFloat = 0
        var pitch: CGFloat = 0
        if let motion = motionManager.deviceMotion {
            if baseAttitude == nil {
                baseAttitude = motion.attitude.copy() as? CMAttitude
            }
            if let base = baseAttitude, let cur = motion.attitude.copy() as? CMAttitude {
                cur.multiply(byInverseOf: base)
                yaw = CGFloat(cur.yaw)
                pitch = CGFloat(cur.pitch)
            }
        }
        updateEyeTransforms(yaw: yaw, pitch: pitch)
    }

    private func updateEyeTransforms(yaw: CGFloat, pitch: CGFloat) {
        let halfW = bounds.width * 0.5
        let w = max(halfW * 0.90 * currentZoom, 120)
        let h = w * (9.0 / 16.0)
        let offsetX = yaw * halfW * 0.65
        let offsetY = pitch * bounds.height * 0.65

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftWeb.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        rightWeb.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        leftWeb.center = CGPoint(x: halfW * 0.5 + offsetX - currentIPD * 0.5, y: bounds.midY + offsetY)
        rightWeb.center = CGPoint(x: halfW * 0.5 + offsetX + currentIPD * 0.5, y: bounds.midY + offsetY)
        CATransaction.commit()
    }

    private func syncRightEyeWithLeft() {
        let js = """
        (function(){
            var v = document.querySelector('video');
            return {
                url: location.href,
                scrollY: window.scrollY || 0,
                hasVideo: !!v,
                time: v ? v.currentTime : 0,
                paused: v ? v.paused : true
            };
        })();
        """
        leftWeb.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self, let dict = result as? [String: Any] else { return }
            if let leftHref = dict["url"] as? String,
               let rightHref = self.rightWeb.url?.absoluteString,
               leftHref != rightHref,
               let u = URL(string: leftHref) {
                self.rightWeb.load(URLRequest(url: u))
                return
            }
            let scrollY = (dict["scrollY"] as? Double) ?? 0
            let hasVideo = (dict["hasVideo"] as? Bool) ?? false
            let time = (dict["time"] as? Double) ?? 0
            let paused = (dict["paused"] as? Bool) ?? true

            var syncJS = "window.scrollTo(0, \(scrollY));"
            if hasVideo {
                syncJS += """
                var rv = document.querySelector('video');
                if (rv) {
                    rv.muted = true;
                    if (Math.abs(rv.currentTime - \(time)) > 0.45) rv.currentTime = \(time);
                    if (\(paused ? "true" : "false")) { rv.pause(); } else { rv.play().catch(function(){}); }
                }
                """
            }
            self.rightWeb.evaluateJavaScript(syncJS, completionHandler: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === leftWeb, let url = webView.url {
            if rightWeb.url?.absoluteString != url.absoluteString {
                rightWeb.load(URLRequest(url: url))
            }
        }
    }
}

struct VRBoxView: UIViewRepresentable {
    @ObservedObject var appState: AppState

    func makeUIView(context: Context) -> VRBoxControllerView {
        let view = VRBoxControllerView(frame: UIScreen.main.bounds)
        view.apply(
            urlString: appState.activeWindow?.urlString ?? "https://www.youtube.com",
            ipd: appState.vrIPD,
            zoom: appState.vrZoom,
            recenterTrigger: appState.vrRecenterTrigger
        )
        return view
    }

    func updateUIView(_ uiView: VRBoxControllerView, context: Context) {
        uiView.apply(
            urlString: appState.activeWindow?.urlString ?? "https://www.youtube.com",
            ipd: appState.vrIPD,
            zoom: appState.vrZoom,
            recenterTrigger: appState.vrRecenterTrigger
        )
    }
}