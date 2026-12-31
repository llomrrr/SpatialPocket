import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("sp_\(UUID().uuidString).mov")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return Self(url: dst)
        }
    }
}

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var pickedItem: PhotosPickerItem?

    private var specularRim: some View {
        Capsule().stroke(
            LinearGradient(
                colors: [Color.white.opacity(0.45), Color.white.opacity(0.14), Color.white.opacity(0.06)],
                startPoint: .top, endPoint: .bottom
            ), lineWidth: 1.0
        )
    }

    var body: some View {
        ZStack {
            SpatialARView(state: state)
                .ignoresSafeArea()
                .clipped()

            if state.immersionDim > 0.01 {
                Color.black.opacity(state.immersionDim).ignoresSafeArea().allowsHitTesting(false)
            }

            if state.isVRMode { vrControls } else { hudControls }
        }
        .onChange(of: state.brightness) { v in UIScreen.main.brightness = CGFloat(v) }
        .onChange(of: pickedItem) { item in
            guard let item = item else { return }
            Task {
                if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                    state.openLocalVideo(url: movie.url)
                } else if let data = try? await item.loadTransferable(type: Data.self) {
                    let dst = FileManager.default.temporaryDirectory.appendingPathComponent("sp_\(UUID().uuidString).jpg")
                    try? data.write(to: dst, options: .atomic)
                    state.openLocalPhoto(url: dst)
                }
                pickedItem = nil
            }
        }
    }

    private var hudControls: some View {
        VStack(spacing: 10) {
            Spacer()
            if state.showQuickMenu {
                HStack(spacing: 10) {
                    Button { state.openYouTube() } label: {
                        Label("YouTube", systemImage: "play.rectangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(specularRim)
                    }.hoverEffect(.highlight)
                    Button { state.openNetflix() } label: {
                        Label("Netflix", systemImage: "film.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(specularRim)
                    }.hoverEffect(.highlight)
                    PhotosPicker(selection: $pickedItem, matching: .any(of: [.images, .videos])) {
                        Label("Photo / Video", systemImage: "photo.on.rectangle.angled")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(specularRim)
                    }.hoverEffect(.highlight)
                }.foregroundColor(.white)
            }

            if state.showAddressBar {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.65))
                    TextField("Search or enter website", text: $state.urlInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .foregroundColor(.white).submitLabel(.go)
                        .onSubmit { state.navigateActive(to: state.urlInput) }
                    Button("Go") { state.navigateActive(to: state.urlInput) }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.white.opacity(0.22), in: Capsule())
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(maxWidth: 440)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(specularRim)
            }

            if state.showQuickSettings {
                VStack(spacing: 12) {
                    Picker("Mode", selection: $state.environmentMode) {
                        ForEach(EnvironmentMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }.pickerStyle(.segmented)
                    HStack(spacing: 10) {
                        Image(systemName: "sun.max.fill").foregroundColor(.white.opacity(0.8))
                        Slider(value: $state.brightness, in: 0.05...1.0)
                    }
                    HStack(spacing: 24) {
                        Button { state.backTrigger &+= 1 } label: { Image(systemName: "chevron.left").frame(width: 36, height: 32) }
                        Button { state.reloadTrigger &+= 1 } label: { Image(systemName: "arrow.clockwise").frame(width: 36, height: 32) }
                        Button { state.forwardTrigger &+= 1 } label: { Image(systemName: "chevron.right").frame(width: 36, height: 32) }
                    }.font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                }
                .padding(16).frame(maxWidth: 340)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(
                    LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            }

            HStack(spacing: 10) {
                dockBtn("plus") { state.showQuickMenu.toggle(); state.showAddressBar = false; state.showQuickSettings = false }
                dockBtn("magnifyingglass") { state.showAddressBar.toggle(); state.showQuickMenu = false; state.showQuickSettings = false }
                dockBtn("eyeglasses") { state.isVRMode = true; state.showQuickMenu = false; state.showAddressBar = false; state.showQuickSettings = false }
                dockBtn("scope") { state.recenterTrigger &+= 1 }
                dockBtn("slider.horizontal.3") { state.showQuickSettings.toggle(); state.showQuickMenu = false; state.showAddressBar = false }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(specularRim)
            .shadow(color: .black.opacity(0.38), radius: 22, y: 10)
            .padding(.bottom, 16)
        }
    }

    private var vrControls: some View {
        VStack {
            Spacer()
            HStack(spacing: 14) {
                Button { state.isVRMode = false } label: {
                    Label("Exit", systemImage: "xmark.circle.fill").font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.white, in: Capsule()).foregroundColor(.black)
                }
                Button(state.environmentMode.rawValue) {
                    state.environmentMode = state.environmentMode == .ar ? .black : .ar
                }.font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.cyan, in: Capsule()).foregroundColor(.black)
                HStack(spacing: 4) { Text("IPD").font(.caption2); Slider(value: $state.vrIPD, in: -1...1).frame(width: 68) }
                HStack(spacing: 4) { Text("Size").font(.caption2); Slider(value: $state.vrZoom, in: 0.65...1.45).frame(width: 68) }
                HStack(spacing: 4) { Text("Curve").font(.caption2); Slider(value: $state.vrLensCurve, in: 0...1).frame(width: 58) }
                Button { state.vrRecenterTrigger &+= 1 } label: { Image(systemName: "scope") }
            }
            .foregroundColor(.white).padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(specularRim)
            .padding(.bottom, 12)
        }
    }

    private func dockBtn(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(.white.opacity(0.94))
                .frame(width: 46, height: 42)
                .contentShape(Rectangle())
        }.hoverEffect(.highlight)
    }
}