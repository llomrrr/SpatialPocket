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
    var offset: CGSize = .zero
    var scaleMultiplier: CGFloat = 1.0
}

final class AppState: ObservableObject {
    @Published var tabs: [BrowserTab] = [
        BrowserTab(title: "YouTube", urlString: "https://www.youtube.com")
    ]
    @Published var activeTabID: UUID?
    @Published var urlBarText: String = "https://www.youtube.com"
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
            target = "https://www.google.com/search?q=\(q)"
        }

        tabs[idx].urlString = target
        urlBarText = target
        if let host = URL(string: target)?.host {
            tabs[idx].title = host.replacingOccurrences(of: "www.", with: "")
        }
    }

    func addTab(title: String = "Google", url: String = "https://www.google.com") {
        let offsetStep = CGFloat(tabs.count % 3 - 1) * 40
        let tab = BrowserTab(title: title, urlString: url, offset: CGSize(width: offsetStep, height: 0))
        tabs.append(tab)
        activeTabID = tab.id
        urlBarText = url
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1 else { return }
        tabs.removeAll { $0.id == id }
        if activeTabID == id, let first = tabs.first {
            activeTabID = first.id
            urlBarText = first.urlString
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
