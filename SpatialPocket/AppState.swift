import SwiftUI
import Combine
import Photos

enum ViewEnvironmentMode: String, CaseIterable {
    case ar = "AR"
    case black = "Black"
}

enum WindowKind: Equatable {
    case web(url: String, isPortrait: Bool = false)
    case gallery
    case localMedia(assetId: String, isVideo: Bool, aspect: CGFloat)
    case pcStream(host: String, port: UInt16, token: String)
}

final class SpatialWindowModel: Identifiable, ObservableObject {
    let id = UUID()
    let isPrimary: Bool
    @Published var kind: WindowKind
    @Published var title: String

    init(isPrimary: Bool, kind: WindowKind, title: String) {
        self.isPrimary = isPrimary
        self.kind = kind
        self.title = title
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var windows: [SpatialWindowModel] = [
        SpatialWindowModel(isPrimary: true, kind: .web(url: "https://www.youtube.com"), title: "YouTube")
    ]
    @Published var activeWindowId: UUID?
    @Published var envMode: ViewEnvironmentMode = .ar
    @Published var isVRMode: Bool = false
    @Published var showSettings: Bool = false
    @Published var cameraDim: Float = 0.0
    @Published var vrIPD: CGFloat = 0.0
    @Published var vrScale: CGFloat = 0.88
    @Published var vrCurve: CGFloat = 0.16
    @Published var vrCameraZoom: CGFloat = 0.76
    @Published var ps4Connected: Bool = false
    @Published var keyboardVisible: Bool = false

    let recenterTrigger = PassthroughSubject<Void, Never>()
    let toggleSettingsTrigger = PassthroughSubject<Void, Never>()
    let toggleKeyboardTrigger = PassthroughSubject<Void, Never>()
    let settingsChangedTrigger = PassthroughSubject<Void, Never>()

    init() {
        activeWindowId = windows.first?.id
    }

    func openYouTube() {
        if let p = windows.first {
            p.kind = .web(url: "https://www.youtube.com", isPortrait: false)
            p.title = "YouTube"
            activeWindowId = p.id
            showSettings = false
            settingsChangedTrigger.send()
        }
    }

    func openInstagram() {
        let model = SpatialWindowModel(
            isPrimary: false,
            kind: .web(url: "https://www.instagram.com", isPortrait: true),
            title: "Instagram"
        )
        windows.append(model)
        activeWindowId = model.id
        showSettings = false
        settingsChangedTrigger.send()
    }

    func openDuckDuckGo() {
        let model = SpatialWindowModel(
            isPrimary: false,
            kind: .web(url: "https://duckduckgo.com", isPortrait: false),
            title: "Web"
        )
        windows.append(model)
        activeWindowId = model.id
        showSettings = false
        settingsChangedTrigger.send()
    }

    func openGallery() {
        if let existing = windows.first(where: { if case .gallery = $0.kind { return true }; return false }) {
            activeWindowId = existing.id
            showSettings = false
            settingsChangedTrigger.send()
            return
        }
        let model = SpatialWindowModel(isPrimary: false, kind: .gallery, title: "Gallery")
        windows.append(model)
        activeWindowId = model.id
        showSettings = false
        settingsChangedTrigger.send()
    }

    func openLocalMedia(asset: PHAsset) {
        let w = CGFloat(max(asset.pixelWidth, 1))
        let h = CGFloat(max(asset.pixelHeight, 1))
        let aspect = w / h
        let isVideo = asset.mediaType == .video
        let model = SpatialWindowModel(
            isPrimary: false,
            kind: .localMedia(assetId: asset.localIdentifier, isVideo: isVideo, aspect: aspect),
            title: isVideo ? "Video" : "Photo"
        )
        windows.append(model)
        activeWindowId = model.id
        showSettings = false
        settingsChangedTrigger.send()
    }

    /// One PC window at a time: a new scan replaces the old stream.
    func openPCStream(host: String, port: UInt16, token: String) {
        windows.removeAll { if case .pcStream = $0.kind { return true }; return false }
        let model = SpatialWindowModel(isPrimary: false, kind: .pcStream(host: host, port: port, token: token), title: "PC")
        windows.append(model)
        activeWindowId = model.id
        showSettings = false
        settingsChangedTrigger.send()
    }

    func closeWindow(_ id: UUID) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[idx].isPrimary {
            showSettings = false
            recenterTrigger.send()
            return
        }
        windows.remove(at: idx)
        if activeWindowId == id {
            activeWindowId = windows.first?.id
        }
        settingsChangedTrigger.send()
    }
}