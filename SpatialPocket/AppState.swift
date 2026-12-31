import SwiftUI
import UIKit

enum EnvironmentMode: String, CaseIterable, Identifiable {
    case ar = "AR"
    case black = "Black"
    case cinema = "Cinema"
    var id: String { rawValue }
}

enum WindowKind: String, Equatable { case youtube, netflix, web }

struct SpatialWindowItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var kind: WindowKind
    var navigationToken: Int
    var isLoading: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    init(id: UUID = UUID(), title: String, urlString: String, kind: WindowKind, navigationToken: Int = 1) {
        self.id = id; self.title = title; self.urlString = urlString; self.kind = kind; self.navigationToken = navigationToken
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var windows: [SpatialWindowItem]
    @Published var activeWindowID: UUID
    @Published var urlInput: String = "https://www.youtube.com"

    @Published var environmentMode: EnvironmentMode = .ar
    @Published var immersionDim: Double = 0.0
    @Published var isVRMode: Bool = false
    @Published var vrIPD: Double = 0.0
    @Published var vrZoom: Double = 1.0
    @Published var vrLensCurve: Double = 0.35
    @Published var vrRecenterTrigger: Int = 0
    @Published var recenterTrigger: Int = 0
    @Published var cinemaReloadToken: Int = 0

    @Published var showQuickMenu: Bool = false
    @Published var showAddressBar: Bool = false
    @Published var showQuickSettings: Bool = false
    @Published var brightness: Double = Double(UIScreen.main.brightness)
    @Published var backTrigger: Int = 0
    @Published var forwardTrigger: Int = 0
    @Published var reloadTrigger: Int = 0

    let maxWindows = 4
    static var cinemaCustomURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("cinema_360.jpg")
    }

    init() {
        let initial = SpatialWindowItem(title: "YouTube", urlString: "https://www.youtube.com", kind: .youtube)
        self.windows = [initial]
        self.activeWindowID = initial.id
    }

    var activeWindow: SpatialWindowItem? { windows.first(where: { $0.id == activeWindowID }) ?? windows.first }
    var hasCustomCinemaImage: Bool { FileManager.default.fileExists(atPath: Self.cinemaCustomURL.path) }

    func saveCinemaImageData(_ data: Data) {
        try? data.write(to: Self.cinemaCustomURL, options: .atomic)
        cinemaReloadToken &+= 1
        environmentMode = .cinema
    }

    func resetCinemaImage() {
        try? FileManager.default.removeItem(at: Self.cinemaCustomURL)
        cinemaReloadToken &+= 1
    }

    func normalizedURLString(from raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "https://www.youtube.com" }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
        if t.contains(".") && !t.contains(" ") { return "https://" + t }
        let enc = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
        return "https://duckduckgo.com/?q=\(enc)"
    }

    func openWindow(kind: WindowKind, title: String, urlString: String) {
        if windows.count >= maxWindows {
            if let idx = windows.firstIndex(where: { $0.id == activeWindowID }) {
                windows[idx].title = title; windows[idx].urlString = urlString
                windows[idx].kind = kind; windows[idx].navigationToken &+= 1
            }
        } else {
            let item = SpatialWindowItem(title: title, urlString: urlString, kind: kind)
            windows.append(item); activeWindowID = item.id
        }
        urlInput = urlString; showQuickMenu = false
    }

    func openYouTube() { openWindow(kind: .youtube, title: "YouTube", urlString: "https://www.youtube.com") }
    func openNetflix() { openWindow(kind: .netflix, title: "Netflix", urlString: "https://www.netflix.com") }

    func selectWindow(id: UUID) {
        guard let item = windows.first(where: { $0.id == id }) else { return }
        activeWindowID = item.id; urlInput = item.urlString
    }

    func closeWindow(id: UUID) {
        if windows.count <= 1 {
            if let idx = windows.firstIndex(where: { $0.id == id }) {
                windows[idx].title = "YouTube"; windows[idx].urlString = "https://www.youtube.com"
                windows[idx].kind = .youtube; windows[idx].navigationToken &+= 1
                urlInput = windows[idx].urlString
            }
            return
        }
        windows.removeAll { $0.id == id }
        if activeWindowID == id, let first = windows.first {
            activeWindowID = first.id; urlInput = first.urlString
        }
    }

    func navigateActive(to raw: String) {
        let normalized = normalizedURLString(from: raw)
        let kind: WindowKind = normalized.contains("youtube") ? .youtube : (normalized.contains("netflix") ? .netflix : .web)
        let title = URL(string: normalized)?.host?.replacingOccurrences(of: "www.", with: "") ?? "Web"
        if let idx = windows.firstIndex(where: { $0.id == activeWindowID }) {
            windows[idx].urlString = normalized; windows[idx].title = title.capitalized
            windows[idx].kind = kind; windows[idx].navigationToken &+= 1
        }
        urlInput = normalized; showAddressBar = false
    }

    func updateWindowMeta(id: UUID, isLoading: Bool, canGoBack: Bool, canGoForward: Bool, title: String?) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[idx].isLoading = isLoading; windows[idx].canGoBack = canGoBack; windows[idx].canGoForward = canGoForward
        if let t = title, !t.isEmpty { windows[idx].title = t }
    }
}