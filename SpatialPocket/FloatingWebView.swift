import SwiftUI
import WebKit

struct FloatingWebView: UIViewRepresentable {
    let urlString: String
    var reloadTrigger: Int
    var backTrigger: Int
    var onURLChanged: (String) -> Void

    private static let chromeDesktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    func makeCoordinator() -> Coordinator {
        Coordinator(onURLChanged: onURLChanged)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.chromeDesktopUA
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.lastURL = urlString

        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastURL != urlString, let url = URL(string: urlString) {
            context.coordinator.lastURL = urlString
            uiView.load(URLRequest(url: url))
        }
        if context.coordinator.lastReload != reloadTrigger {
            context.coordinator.lastReload = reloadTrigger
            uiView.reload()
        }
        if context.coordinator.lastBack != backTrigger {
            context.coordinator.lastBack = backTrigger
            if uiView.canGoBack { uiView.goBack() }
        }
    }

    class Coordinator: NSObject, WKNavigationDelegate {
        var lastURL: String = ""
        var lastReload: Int = 0
        var lastBack: Int = 0
        var onURLChanged: (String) -> Void

        init(onURLChanged: @escaping (String) -> Void) {
            self.onURLChanged = onURLChanged
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // Block native app redirects (e.g. youtube://) so everything stays in our browser
            if let scheme = navigationAction.request.url?.scheme?.lowercased(),
               scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let current = webView.url?.absoluteString {
                lastURL = current
                onURLChanged(current)
            }
        }
    }
}
