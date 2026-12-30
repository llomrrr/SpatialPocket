import SwiftUI
import UIKit
import MediaPlayer

enum EnvironmentMode: String, CaseIterable, Identifiable {
    case passthrough = "AR"
    case blackout = "Black"
    case cinema = "Cinema"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .passthrough: return "camera.viewfinder"
        case .blackout: return "moon.fill"
        case .cinema: return "film.fill"
        }
    }
}

struct BrowserTab: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var urlString: String
}

final class AppState: ObservableObject {
    @Published var tabs: [BrowserTab] = [
        BrowserTab(title: "DuckDuckGo", urlString: "https://duckduckgo.com")
    ]
    @Published var activeTabID: UUID?
    @Published var urlBarText: String = "https://duckduckgo.com"
    @Published var navigationToken: Int = 0
    @Published var environmentMode: EnvironmentMode = .passthrough
    @Published var immersionDim: Double = 0.0
    @Published var isPinned: Bool = true
    @Published var recenterTrigger: Int = 0
    @Published var showQuickSettings: Bool = false
    @Published var showTabStrip: Bool = false
    @Published var brightness: Double = Double(UIScreen.main.brightness)

    init() {
        activeTabID = tabs.first?.id
    }

    var activeTabIndex: Int? {
        tabs.firstIndex { $0.id == activeTabID }
    }

    func navigateActiveTab(to raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = activeTabIndex else { return }

        let target: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            target = trimmed
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            target = "https://" + trimmed
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            target = "https://duckduckgo.com/?q=\(q)"
        }

        tabs[idx].urlString = target
        urlBarText = target
        if let host = URL(string: target)?.host {
            tabs[idx].title = host.replacingOccurrences(of: "www.", with: "")
        }
        navigationToken += 1
    }

    func syncCurrentURL(_ newURL: String) {
        urlBarText = newURL
        if let idx = activeTabIndex {
            tabs[idx].urlString = newURL
            if let host = URL(string: newURL)?.host {
                tabs[idx].title = host.replacingOccurrences(of: "www.", with: "")
            }
        }
        // Does NOT bump navigationToken -> zero infinite reload loops!
    }

    func switchToTab(_ tab: BrowserTab) {
        activeTabID = tab.id
        urlBarText = tab.urlString
        navigationToken += 1
    }

    func addTab(title: String = "DuckDuckGo", url: String = "https://duckduckgo.com") {
        let tab = BrowserTab(title: title, urlString: url)
        tabs.append(tab)
        activeTabID = tab.id
        urlBarText = url
        navigationToken += 1
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1 else { return }
        tabs.removeAll { $0.id == id }
        if activeTabID == id, let first = tabs.first {
            switchToTab(first)
        }
    }

    func updateBrightness(_ value: Double) {
        brightness = value
        UIScreen.main.brightness = CGFloat(value)
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = .white
        return view
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
