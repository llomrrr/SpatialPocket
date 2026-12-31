import SwiftUI
import PhotosUI

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var selectedPhoto: PhotosPickerItem?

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
        .onChange(of: selectedPhoto) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    state.saveCinemaImageData(data)
                }
            }
        }
    }

    private var hudControls: some View {
        VStack {
            Spacer()
            if state.showQuickMenu {
                HStack(spacing: 12) {
                    Button { state.openYouTube() } label: {
                        Label("YouTube", systemImage: "play.rectangle.fill")
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }.hoverEffect(.highlight)
                    Button { state.openNetflix() } label: {
                        Label("Netflix", systemImage: "film.fill")
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }.hoverEffect(.highlight)
                }.foregroundColor(.white).padding(.bottom, 8)
            }

            if state.showAddressBar {
                HStack {
                    TextField("URL or search...", text: $state.urlInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .foregroundColor(.white).submitLabel(.go)
                        .onSubmit { state.navigateActive(to: state.urlInput) }
                    Button("Go") { state.navigateActive(to: state.urlInput) }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.white.opacity(0.2), in: Capsule())
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: 420)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 8)
            }

            if state.showQuickSettings {
                VStack(spacing: 10) {
                    Picker("Mode", selection: $state.environmentMode) {
                        ForEach(EnvironmentMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Image(systemName: "sun.max.fill")
                        Slider(value: $state.brightness, in: 0.05...1.0)
                    }
                    HStack {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label("360° World", systemImage: "globe").font(.footnote.bold())
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }
                        if state.hasCustomCinemaImage {
                            Button("Reset") { state.resetCinemaImage() }
                                .font(.footnote).padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.red.opacity(0.35), in: Capsule())
                        }
                        Spacer()
                        Button { state.backTrigger &+= 1 } label: { Image(systemName: "chevron.left") }
                        Button { state.reloadTrigger &+= 1 } label: { Image(systemName: "arrow.clockwise") }
                        Button { state.forwardTrigger &+= 1 } label: { Image(systemName: "chevron.right") }
                    }.foregroundColor(.white)
                }
                .padding(14).frame(maxWidth: 360)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                .padding(.bottom, 8)
            }

            HStack(spacing: 18) {
                dockBtn("plus") { state.showQuickMenu.toggle(); state.showAddressBar = false; state.showQuickSettings = false }
                dockBtn("magnifyingglass") { state.showAddressBar.toggle(); state.showQuickMenu = false; state.showQuickSettings = false }
                dockBtn("eyeglasses") { state.isVRMode = true; state.showQuickMenu = false; state.showAddressBar = false; state.showQuickSettings = false }
                dockBtn("scope") { state.recenterTrigger &+= 1 }
                dockBtn("slider.horizontal.3") { state.showQuickSettings.toggle(); state.showQuickMenu = false; state.showAddressBar = false }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7))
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
                    let all = EnvironmentMode.allCases
                    let idx = all.firstIndex(of: state.environmentMode) ?? 0
                    state.environmentMode = all[(idx + 1) % all.count]
                }.font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.cyan, in: Capsule()).foregroundColor(.black)
                HStack(spacing: 4) { Text("IPD").font(.caption2); Slider(value: $state.vrIPD, in: -1...1).frame(width: 68) }
                HStack(spacing: 4) { Text("Size").font(.caption2); Slider(value: $state.vrZoom, in: 0.65...1.45).frame(width: 68) }
                HStack(spacing: 4) { Text("Curve").font(.caption2); Slider(value: $state.vrLensCurve, in: 0...1).frame(width: 58) }
                Button { state.vrRecenterTrigger &+= 1 } label: { Image(systemName: "scope") }
            }
            .foregroundColor(.white).padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 12)
        }
    }

    private func dockBtn(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                .frame(width: 38, height: 38).background(Color.white.opacity(0.12), in: Circle())
        }.hoverEffect(.highlight)
    }
}