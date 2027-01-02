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
    @Published var isPrimary: Bool // exactly one window is primary; only AppState changes it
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
    @Published var showHome: Bool = false
    @Published var cameraDim: Float = 0.0
    @Published var vrIPD: CGFloat = 0.0
    @Published var vrScale: CGFloat = 0.88
    @Published var vrCurve: CGFloat = 0.16
    @Published var screenCurve: CGFloat = 0.4
    @Published var ps4Connected: Bool = false
    @Published var keyboardVisible: Bool = false
    @Published var ambilight: Bool = true
    @Published var tiltEnabled: Bool = true
    @Published var spatialAudio: Bool = true
    @Published var webMicrophone: Bool = true
    @Published var mixWebAudio: Bool = false
    @Published var stabilization: Bool = true

    let recenterTrigger = PassthroughSubject<Void, Never>()
    let toggleHomeTrigger = PassthroughSubject<Void, Never>()
    let toggleKeyboardTrigger = PassthroughSubject<Void, Never>()
    let settingsChangedTrigger = PassthroughSubject<Void, Never>()

    init() {
        activeWindowId = windows.first?.id
    }

    private func open(_ model: SpatialWindowModel) {
        windows.append(model)
        focus(model.id)
    }

    /// Makes a window the active one and closes Home.
    func focus(_ id: UUID) {
        activeWindowId = id
        showHome = false
        settingsChangedTrigger.send()
    }

    func openWeb(_ url: String, title: String, isPortrait: Bool = false) {
        open(SpatialWindowModel(isPrimary: false, kind: .web(url: url, isPortrait: isPortrait), title: title))
    }

    /// Home button: this window takes over the Gear; its content keeps playing.
    func promoteToPrimary(_ id: UUID) {
        guard let next = windows.first(where: { $0.id == id }), !next.isPrimary else { return }
        windows.forEach { $0.isPrimary = ($0.id == id) }
        focus(id)
    }

    func openGallery() {
        if let existing = windows.first(where: { if case .gallery = $0.kind { return true }; return false }) {
            focus(existing.id)
            return
        }
        open(SpatialWindowModel(isPrimary: false, kind: .gallery, title: "Gallery"))
    }

    func openLocalMedia(asset: PHAsset) {
        let w = CGFloat(max(asset.pixelWidth, 1))
        let h = CGFloat(max(asset.pixelHeight, 1))
        let aspect = w / h
        let isVideo = asset.mediaType == .video
        open(SpatialWindowModel(
            isPrimary: false,
            kind: .localMedia(assetId: asset.localIdentifier, isVideo: isVideo, aspect: aspect),
            title: isVideo ? "Video" : "Photo"
        ))
    }

    /// One PC window at a time: a new scan replaces the old stream.
    func openPCStream(host: String, port: UInt16, token: String) {
        let isPC: (SpatialWindowModel) -> Bool = { if case .pcStream = $0.kind { return true }; return false }
        let wasPrimary = windows.contains { isPC($0) && $0.isPrimary } // never leave the app without a primary window
        windows.removeAll(where: isPC)
        open(SpatialWindowModel(isPrimary: wasPrimary, kind: .pcStream(host: host, port: port, token: token), title: "PC"))
    }

    func closeWindow(_ id: UUID) {
        guard let idx = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[idx].isPrimary {
            showHome = false
            recenterTrigger.send()
            return
        }
        windows.remove(at: idx)
        if activeWindowId == id {
            activeWindowId = windows.first(where: { $0.isPrimary })?.id
        }
        settingsChangedTrigger.send()
    }
}
