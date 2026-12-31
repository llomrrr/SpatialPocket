import SwiftUI
import UIKit

enum EnvironmentMode: String, CaseIterable, Identifiable {
    case ar = "AR"
    case black = "Black"
    var id: String { rawValue }
}

enum WindowKind: String, Equatable {
    case youtube, netflix, instagram, web, gallery, photo, video
}

struct SpatialWindowItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var kind: WindowKind
    var isPrimary: Bool
    var navigationToken: Int
    var localAssetID: String?
    var isLoading: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false

    init(id: UUID = UUID(), title: String, urlString: String, kind: WindowKind, isPrimary: Bool = false, navigationToken: Int = 1, localAssetID: String? = nil) {
        self.id = id; self.title = title; self.urlString = urlString; self.kind = kind
        self.isPrimary = isPrimary; self.navigationToken = navigationToken; self.localAssetID = localAssetID
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var windows: [SpatialWindowItem]
    @Published var activeWindowID: UUID
    @Published var urlInput: String = "https://www.youtube.com"

    @Published var environmentMode: EnvironmentMode = .ar
    @Published var cameraDim: Double = 0.0 // Real-world AR camera brightness dimmer
    @Published var brightness: Double = Double(UIScreen.main.brightness)

    @Published var isVRMode: Bool = false
    @Published var vrIPD: Double = 0.0
    @Published var vrZoom: Double = 1.0
    @Published var vrLensCurve: Double = 0.42
    @Published var vrRecenterTrigger: Int = 0
    @Published var recenterTrigger: Int = 0

    // Settings overlay fades INSIDE the primary window without pausing its content
    @Published var showPrimarySettings: Bool = false
    @Published var showAddressBar: Bool = false
    @Published var showGlassKeyboard: Bool = false

    @Published var backTrigger: Int = 0
    @Published var forwardTrigger: Int = 0
    @Published var reloadTrigger: Int = 0
    @Published var ps4Connected: Bool = false

    let maxWindows = 4

    init() {
        let initial = SpatialWindowItem(title: "YouTube", urlString: "https://www.youtube.com", kind: .youtube, isPrimary: true)
        self.windows = [initial]
        self.activeWindowID = initial.id
    }

    var activeWindow: SpatialWindowItem? { windows.first(where: { $0.id == activeWindowID }) ?? windows.first }

    func normalizedURLString(from raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "https://www.youtube.com" }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
        if t.contains(".") && !t.contains(" ") { return "https://" + t }
        let enc = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
        return "https://duckduckgo.com/?q=\(enc)"
    }

    func openWindow(kind: WindowKind, title: String, urlString: String, localAssetID: String? = nil) {
        if windows.count >= maxWindows {
            if let idx = windows.firstIndex(where: { !$0.isPrimary }) ?? windows.firstIndex(where: { $0.id == activeWindowID }) {
                windows[idx].title = title; windows[idx].urlString = urlString
                windows[idx].kind = kind; windows[idx].localAssetID = localAssetID
                windows[idx].navigationToken &+= 1
                activeWindowID = windows[idx].id
            }
        } else {
            let item = SpatialWindowItem(title: title, urlString: urlString, kind: kind, isPrimary: false, localAssetID: localAssetID)
            windows.append(item); activeWindowID = item.id
        }
        urlInput = urlString
        showPrimarySettings = false
    }

    func openYouTube() { openWindow(kind: .youtube, title: "YouTube", urlString: "https://www.youtube.com") }
    func openNetflix() { openWindow(kind: .netflix, title: "Netflix", urlString: "https://www.netflix.com") }
    func openInstagram() { openWindow(kind: .instagram, title: "Instagram", urlString: "https://www.instagram.com") }
    func openGallery() { openWindow(kind: .gallery, title: "Gallery", urlString: "spatial://gallery") }
    func openPhotoAsset(id: String) { openWindow(kind: .photo, title: "Photo", urlString: "spatial://photo/\(id)", localAssetID: id) }
    func openVideoAsset(id: String) { openWindow(kind: .video, title: "Video", urlString: "spatial://video/\(id)", localAssetID: id) }

    func selectWindow(id: UUID) {
        guard let item = windows.first(where: { $0.id == id }) else { return }
        activeWindowID = item.id; urlInput = item.urlString
    }

    func closeWindow(id: UUID) {
        guard let item = windows.first(where: { $0.id == id }) else { return }
        if item.isPrimary {
            if let idx = windows.firstIndex(where: { $0.id == id }) {
                windows[idx].title = "YouTube"; windows[idx].urlString = "https://www.youtube.com"
                windows[idx].kind = .youtube; windows[idx].navigationToken &+= 1
                urlInput = windows[idx].urlString
                showPrimarySettings = false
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
        let kind: WindowKind = normalized.contains("instagram") ? .instagram : (normalized.contains("youtube") ? .youtube : (normalized.contains("netflix") ? .netflix : .web))
        let title = URL(string: normalized)?.host?.replacingOccurrences(of: "www.", with: "") ?? "Web"
        if let idx = windows.firstIndex(where: { $0.id == activeWindowID }) {
            windows[idx].urlString = normalized; windows[idx].title = title.capitalized
            windows[idx].kind = kind; windows[idx].navigationToken &+= 1
        }
        urlInput = normalized; showAddressBar = false; showGlassKeyboard = false; showPrimarySettings = false
    }

    func updateWindowMeta(id: UUID, isLoading: Bool, canGoBack: Bool, canGoForward: Bool, title: String?) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[idx].isLoading = isLoading; windows[idx].canGoBack = canGoBack; windows[idx].canGoForward = canGoForward
        if let t = title, !t.isEmpty { windows[idx].title = t }
    }
}