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
    var scale: CGFloat = 1.0
    var isVisible: Bool = true
}

final class AppState: ObservableObject {
    @Published var tabs: [BrowserTab] = [
        BrowserTab(title: "YouTube", urlString: "https://m.youtube.com")
    ]
    @Published var activeTabID: UUID?
    @Published var environmentMode: EnvironmentMode = .passthrough
    @Published var immersionDim: Double = 0.0
    @Published var isPinned: Bool = true
    @Published var recenterTrigger: Int = 0
    @Published var showQuickSettings: Bool = false
    @Published var brightness: Double = Double(UIScreen.main.brightness)
    @Published var vrModeEnabled: Bool = false

    init() {
        activeTabID = tabs.first?.id
    }

    func addTab(title: String = "New Tab", url: String = "https://www.google.com") {
        let idx = tabs.count
        let initialOffset = CGSize(width: CGFloat((idx % 3) - 1) * 36, height: CGFloat(idx) * 20)
        let tab = BrowserTab(title: title, urlString: url, offset: initialOffset)
        tabs.append(tab)
        activeTabID = tab.id
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1 else { return }
        tabs.removeAll { $0.id == id }
        if activeTabID == id {
            activeTabID = tabs.first?.id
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
