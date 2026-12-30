import SwiftUI
import UIKit

enum EnvironmentMode: String, CaseIterable, Identifiable {
    case ar = "AR"
    case black = "Black"
    case cinema = "Cinema"
    var id: String { rawValue }
}

struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var icon: String

    init(id: UUID = UUID(), title: String, urlString: String, icon: String = "globe") {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.icon = icon
    }
}

struct PresetSite: Identifiable {
    let id = UUID()
    let name: String
    let url: String
    let icon: String
    let color: Color
}

@MainActor
final class AppState: ObservableObject {
    @Published var tabs: [BrowserTab] = [
        BrowserTab(title: "DuckDuckGo", urlString: "https://duckduckgo.com", icon: "magnifyingglass")
    ]
    @Published var activeTabID: UUID
    @Published var urlInput: String = "https://duckduckgo.com"
    @Published var navigationToken: Int = 0

    @Published var environmentMode: EnvironmentMode = .ar
    @Published var immersionDim: Double = 0.0
    @Published var isPinned: Bool = true
    @Published var recenterTrigger: Int = 0

    @Published var showLauncher: Bool = false
    @Published var showAddressBar: Bool = false
    @Published var showQuickSettings: Bool = false
    @Published var showTabStrip: Bool = false
    @Published var handTrackingEnabled: Bool = false

    @Published var brightness: Double = Double(UIScreen.main.brightness)
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var backTrigger: Int = 0
    @Published var forwardTrigger: Int = 0
    @Published var reloadTrigger: Int = 0

    let presetSites: [PresetSite] = [
        PresetSite(name: "DuckDuckGo", url: "https://duckduckgo.com", icon: "magnifyingglass", color: .orange),
        PresetSite(name: "YouTube", url: "https://www.youtube.com", icon: "play.rectangle.fill", color: .red),
        PresetSite(name: "Google", url: "https://www.google.com", icon: "globe", color: .blue),
        PresetSite(name: "Reddit", url: "https://www.reddit.com", icon: "bubble.left.and.bubble.right.fill", color: .orange),
        PresetSite(name: "X", url: "https://x.com", icon: "at", color: .gray),
        PresetSite(name: "Wikipedia", url: "https://www.wikipedia.org", icon: "book.fill", color: .white),
        PresetSite(name: "Netflix", url: "https://www.netflix.com", icon: "film.fill", color: .red),
        PresetSite(name: "GitHub", url: "https://github.com", icon: "chevron.left.forwardslash.chevron.right", color: .purple)
    ]

    init() {
        let initial = BrowserTab(title: "DuckDuckGo", urlString: "https://duckduckgo.com", icon: "magnifyingglass")
        self.tabs = [initial]
        self.activeTabID = initial.id
    }

    var activeTab: BrowserTab {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs[0]
    }

    func normalizedURLString(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "https://duckduckgo.com" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.contains(".") && !trimmed.contains(" ") {
            return "https://" + trimmed
        }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        return "https://duckduckgo.com/?q=\(encoded)"
    }

    func navigate(to raw: String) {
        let finalURL = normalizedURLString(from: raw)
        if let idx = tabs.firstIndex(where: { $0.id == activeTabID }) {
            tabs[idx].urlString = finalURL
            tabs[idx].title = URL(string: finalURL)?.host?.replacingOccurrences(of: "www.", with: "") ?? "Web"
        }
        urlInput = finalURL
        navigationToken &+= 1
        showAddressBar = false
        showLauncher = false
    }

    func openPreset(_ site: PresetSite) {
        if let idx = tabs.firstIndex(where: { $0.id == activeTabID }) {
            tabs[idx].urlString = site.url
            tabs[idx].title = site.name
            tabs[idx].icon = site.icon
        }
        urlInput = site.url
        navigationToken &+= 1
        showLauncher = false
    }

    func addTab() {
        let tab = BrowserTab(title: "DuckDuckGo", urlString: "https://duckduckgo.com", icon: "magnifyingglass")
        tabs.append(tab)
        activeTabID = tab.id
        urlInput = tab.urlString
        navigationToken &+= 1
    }

    func selectTab(_ tab: BrowserTab) {
        activeTabID = tab.id
        urlInput = tab.urlString
        navigationToken &+= 1
        showTabStrip = false
    }

    func closeTab(_ tab: BrowserTab) {
        guard tabs.count > 1 else { return }
        tabs.removeAll { $0.id == tab.id }
        if activeTabID == tab.id, let first = tabs.first {
            activeTabID = first.id
            urlInput = first.urlString
            navigationToken &+= 1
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