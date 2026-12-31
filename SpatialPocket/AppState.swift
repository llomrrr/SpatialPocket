import SwiftUI
import UIKit

enum EnvironmentMode: String, CaseIterable, Identifiable {
    case ar = "AR"
    case black = "Black"
    case cinema = "Cinema"
    var id: String { rawValue }
}

enum WindowKind: String, Equatable {
    case youtube
    case netflix
    case web
}

struct SpatialWindowItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var kind: WindowKind
    var navigationToken: Int
    var isPinned: Bool = true
    var isLoading: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false

    init(id: UUID = UUID(), title: String, urlString: String, kind: WindowKind, navigationToken: Int = 1, isPinned: Bool = true) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.kind = kind
        self.navigationToken = navigationToken
        self.isPinned = isPinned
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var windows: [SpatialWindowItem]
    @Published var activeWindowID: UUID
    @Published var urlInput: String = "https://www.youtube.com"

    @Published var environmentMode: EnvironmentMode = .ar
    @Published var immersionDim: Double = 0.0
    @Published var occlusionEnabled: Bool = false
    @Published var isVRMode: Bool = false
    @Published var vrIPD: Double = 0.0
    @Published var vrZoom: Double = 1.0
    @Published var vrLensCurve: Double = 0.35
    @Published var recenterTrigger: Int = 0

    @Published var showQuickMenu: Bool = false
    @Published var showAddressBar: Bool = false
    @Published var showQuickSettings: Bool = false

    @Published var brightness: Double = Double(UIScreen.main.brightness)
    @Published var backTrigger: Int = 0
    @Published var forwardTrigger: Int = 0
    @Published var reloadTrigger: Int = 0

    let maxWindows = 4

    init() {
        let initial = SpatialWindowItem(
            title: "YouTube",
            urlString: "https://www.youtube.com",
            kind: .youtube,
            navigationToken: 1,
            isPinned: true
        )
        self.windows = [initial]
        self.activeWindowID = initial.id
    }

    var activeWindow: SpatialWindowItem? {
        windows.first(where: { $0.id == activeWindowID }) ?? windows.first
    }

    func normalizedURLString(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "https://www.youtube.com" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.contains(".") && !trimmed.contains(" ") {
            return "https://" + trimmed
        }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        return "https://duckduckgo.com/?q=\(encoded)"
    }

    func openWindow(kind: WindowKind, title: String, urlString: String) {
        if windows.count >= maxWindows {
            if let idx = windows.firstIndex(where: { $0.id == activeWindowID }) {
                windows[idx].title = title
                windows[idx].urlString = urlString
                windows[idx].kind = kind
                windows[idx].navigationToken &+= 1
                urlInput = urlString
            }
        } else {
            let item = SpatialWindowItem(
                title: title,
                urlString: urlString,
                kind: kind,
                navigationToken: 1,
                isPinned: true
            )
            windows.append(item)
            activeWindowID = item.id
            urlInput = urlString
        }
        showQuickMenu = false
    }

    func openYouTube() {
        openWindow(kind: .youtube, title: "YouTube", urlString: "https://www.youtube.com")
    }

    func openNetflix() {
        openWindow(kind: .netflix, title: "Netflix", urlString: "https://www.netflix.com")
    }

    func selectWindow(id: UUID) {
        guard let item = windows.first(where: { $0.id == id }) else { return }
        activeWindowID = item.id
        urlInput = item.urlString
    }

    func toggleWindowPin(id: UUID) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[idx].isPinned.toggle()
    }

    func closeWindow(id: UUID) {
        if windows.count <= 1 {
            if let idx = windows.firstIndex(where: { $0.id == id }) {
                windows[idx].title = "YouTube"
                windows[idx].urlString = "https://www.youtube.com"
                windows[idx].kind = .youtube
                windows[idx].isPinned = true
                windows[idx].navigationToken &+= 1
                urlInput = windows[idx].urlString
            }
            return
        }
        windows.removeAll { $0.id == id }
        if activeWindowID == id, let first = windows.first {
            activeWindowID = first.id
            urlInput = first.urlString
        }
    }

    func navigateActive(to raw: String) {
        let finalURL = normalizedURLString(from: raw)
        if let idx = windows.firstIndex(where: { $0.id == activeWindowID }) {
            windows[idx].urlString = finalURL
            windows[idx].title = URL(string: finalURL)?.host?.replacingOccurrences(of: "www.", with: "") ?? "Web"
            windows[idx].kind = .web
            windows[idx].navigationToken &+= 1
        }
        urlInput = finalURL
        showAddressBar = false
        showQuickMenu = false
    }

    func updateNavigationState(id: UUID, isLoading: Bool, canBack: Bool, canForward: Bool, urlStr: String?) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[idx].isLoading != isLoading { windows[idx].isLoading = isLoading }
        if windows[idx].canGoBack != canBack { windows[idx].canGoBack = canBack }
        if windows[idx].canGoForward != canForward { windows[idx].canGoForward = canForward }
        if id == activeWindowID, let urlStr = urlStr, !urlStr.isEmpty {
            if windows[idx].urlString != urlStr {
                windows[idx].urlString = urlStr
            }
        }
    }

    func recenter() {
        recenterTrigger &+= 1
    }

    func setBrightness(_ value: Double) {
        let clamped = min(max(value, 0.05), 1.0)
        brightness = clamped
        UIScreen.main.brightness = CGFloat(clamped)
    }
}