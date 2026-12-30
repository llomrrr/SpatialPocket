import SwiftUI
import MediaPlayer

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsVolumeSlider = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var appState = AppState()
    @State private var showVRControls = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if appState.isVRMode {
                    VRBoxView(appState: appState)
                        .ignoresSafeArea()
                        .clipped()
                        .zIndex(0)

                    vrOverlayControls
                        .padding(.bottom, max(geo.safeAreaInsets.bottom, 10))
                        .zIndex(100)
                } else {
                    SpatialARView(appState: appState)
                        .ignoresSafeArea()
                        .clipped()
                        .zIndex(0)

                    VStack(spacing: 10) {
                        if appState.showAddressBar {
                            addressBarPill
                        }
                        Spacer()

                        if appState.showQuickMenu {
                            quickOpenMenu
                                .transition(.scale(scale: 0.92).combined(with: .opacity))
                        }

                        if appState.showQuickSettings {
                            quickSettingsGlassCard
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        minimalFloatingDock
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, max(geo.safeAreaInsets.top, 12))
                    .padding(.bottom, max(geo.safeAreaInsets.bottom, 12))
                    .zIndex(100)
                }
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    private var vrOverlayControls: some View {
        VStack {
            Spacer()
            if showVRControls {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            appState.isVRMode = false
                        }
                    } label: {
                        Label("Exit", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white, in: Capsule())
                    }
                    .hoverEffect(.highlight)

                    Button {
                        appState.vrPassthroughAR.toggle()
                    } label: {
                        Text(appState.vrPassthroughAR ? "AR" : "Black")
                            .font(.caption.weight(.bold))
                            .foregroundColor(appState.vrPassthroughAR ? .black : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appState.vrPassthroughAR ? Color.cyan : Color.white.opacity(0.18), in: Capsule())
                    }
                    .hoverEffect(.highlight)

                    HStack(spacing: 4) {
                        Text("IPD")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.8))
                        Slider(value: $appState.vrIPD, in: -36...36)
                            .frame(width: 72)
                            .tint(.cyan)
                    }

                    HStack(spacing: 4) {
                        Text("Size")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.8))
                        Slider(value: $appState.vrZoom, in: 0.65...1.45)
                            .frame(width: 72)
                            .tint(.white)
                    }

                    Button {
                        appState.vrRecenterTrigger &+= 1
                    } label: {
                        Image(systemName: "scope")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                    .hoverEffect(.highlight)

                    Button {
                        showVRControls = false
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .hoverEffect(.highlight)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 1))
            } else {
                Button {
                    showVRControls = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white.opacity(0.65))
                        .padding(10)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .hoverEffect(.highlight)
            }
        }
    }

    private var addressBarPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.7))

            TextField("Search or enter URL...", text: $appState.urlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .submitLabel(.go)
                .foregroundColor(.white)
                .onSubmit {
                    appState.navigateActive(to: appState.urlInput)
                }

            Button {
                appState.navigateActive(to: appState.urlInput)
            } label: {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.cyan)
            }
            .hoverEffect(.highlight)

            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.showAddressBar = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white.opacity(0.6))
            }
            .hoverEffect(.highlight)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 1))
    }

    private var quickOpenMenu: some View {
        HStack(spacing: 18) {
            quickMenuTile(title: "YouTube", icon: "play.rectangle.fill", color: .red) {
                appState.openYouTube()
            }
            quickMenuTile(title: "Netflix", icon: "film.fill", color: .red) {
                appState.openNetflix()
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color.white.opacity(0.32), lineWidth: 1))
    }

    private func quickMenuTile(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.22))
                        .frame(width: 58, height: 58)
                        .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(color)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 96)
            .padding(.vertical, 6)
        }
        .hoverEffect(.highlight)
    }

    private var quickSettingsGlassCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(EnvironmentMode.allCases) { mode in
                    Button {
                        appState.environmentMode = mode
                    } label: {
                        Text(mode.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(appState.environmentMode == mode ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(appState.environmentMode == mode ? Color.white : Color.white.opacity(0.14), in: Capsule())
                    }
                    .hoverEffect(.highlight)
                }
            }

            if appState.environmentMode == .ar {
                HStack {
                    Image(systemName: "circle.lefthalf.filled")
                        .foregroundColor(.white.opacity(0.8))
                    Slider(value: $appState.immersionDim, in: 0...0.85)
                        .tint(.cyan)
                }
            } else {
                Text("الكاميرا مطفية فعلياً لتوفير البطارية وتخفيف الحرارة (CoreMotion)")
                    .font(.caption2)
                    .foregroundColor(.green.opacity(0.9))
            }

            HStack {
                Image(systemName: "sun.max.fill")
                    .foregroundColor(.yellow)
                Slider(value: Binding(
                    get: { appState.brightness },
                    set: { appState.setBrightness($0) }
                ), in: 0.05...1.0)
                    .tint(.yellow)
            }

            HStack {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundColor(.white.opacity(0.85))
                SystemVolumeSlider()
                    .frame(height: 28)
            }

            HStack {
                Button {
                    appState.backTrigger &+= 1
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .disabled(!(appState.activeWindow?.canGoBack ?? false))
                .hoverEffect(.highlight)

                Button {
                    appState.reloadTrigger &+= 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .hoverEffect(.highlight)

                Button {
                    appState.forwardTrigger &+= 1
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .disabled(!(appState.activeWindow?.canGoForward ?? false))
                .hoverEffect(.highlight)
            }
            .foregroundColor(.white)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .padding(16)
        .frame(maxWidth: 360)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.28), lineWidth: 1))
    }

    private var minimalFloatingDock: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                dockButton(icon: "plus", active: appState.showQuickMenu) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        appState.showQuickSettings = false
                        appState.showQuickMenu.toggle()
                    }
                }
                if appState.windows.count > 1 {
                    Text("\(appState.windows.count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 15, height: 15)
                        .background(Color.cyan, in: Circle())
                        .offset(x: 3, y: -3)
                        .allowsHitTesting(false)
                }
            }

            dockButton(icon: "magnifyingglass", active: appState.showAddressBar) {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.showAddressBar.toggle()
                }
            }

            dockButton(icon: "eyeglasses", active: appState.isVRMode) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                    appState.showQuickMenu = false
                    appState.showQuickSettings = false
                    appState.showAddressBar = false
                    appState.isVRMode = true
                    showVRControls = true
                }
            }

            dockButton(icon: "scope", active: false) {
                appState.recenter()
            }

            dockButton(icon: appState.isPinned ? "pin.fill" : "pin.slash", active: appState.isPinned) {
                appState.isPinned.toggle()
            }

            dockButton(icon: "slider.horizontal.3", active: appState.showQuickSettings) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                    appState.showQuickSettings.toggle()
                    appState.showQuickMenu = false
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.32), lineWidth: 1))
        .rotation3DEffect(.degrees(5), axis: (x: 1, y: 0, z: 0))
    }

    private func dockButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(active ? .black : .white)
                .frame(width: 38, height: 38)
                .background(active ? Color.white : Color.white.opacity(0.12), in: Circle())
        }
        .hoverEffect(.highlight)
    }
}