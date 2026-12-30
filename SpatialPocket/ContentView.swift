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
    @StateObject private var handTracker = HandTracker()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                SpatialARView(appState: appState, handTracker: handTracker)
                    .ignoresSafeArea()
                    .clipped()
                    .zIndex(0)

                // HUD Layer
                ZStack {
                    if appState.handTrackingEnabled, let norm = handTracker.cursorNormalized, handTracker.handDetected {
                        Circle()
                            .fill(handTracker.isPinching ? Color.cyan : Color.cyan.opacity(0.65))
                            .frame(width: handTracker.isPinching ? 18 : 24, height: handTracker.isPinching ? 18 : 24)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: 2)
                            )
                            .shadow(color: .cyan.opacity(0.8), radius: 8)
                            .position(x: norm.x * geo.size.width, y: norm.y * geo.size.height)
                            .allowsHitTesting(false)
                    }

                    VStack(spacing: 10) {
                        if appState.showAddressBar {
                            addressBarPill
                        }
                        if appState.showTabStrip {
                            tabStripPill
                        }
                        Spacer()
                        if appState.showLauncher {
                            appLauncherGrid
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
                }
                .zIndex(100)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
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
                    appState.navigate(to: appState.urlInput)
                }

            Button {
                appState.navigate(to: appState.urlInput)
            } label: {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.cyan)
            }

            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.showAddressBar = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 1))
    }

    private var tabStripPill: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(appState.tabs) { tab in
                    HStack(spacing: 6) {
                        Button {
                            appState.selectTab(tab)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.icon)
                                    .font(.caption)
                                Text(tab.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(tab.id == appState.activeTabID ? .black : .white)
                        }
                        if appState.tabs.count > 1 {
                            Button {
                                appState.closeTab(tab)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(tab.id == appState.activeTabID ? .black.opacity(0.7) : .white.opacity(0.7))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(tab.id == appState.activeTabID ? Color.white : Color.white.opacity(0.16), in: Capsule())
                }

                Button {
                    appState.addTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.white.opacity(0.2), in: Circle())
                }
            }
            .padding(8)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.25), lineWidth: 1))
    }

    private var appLauncherGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)
        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(appState.presetSites) { site in
                Button {
                    appState.openPreset(site)
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(site.color.opacity(0.22))
                                .frame(width: 54, height: 54)
                                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                            Image(systemName: site.icon)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(site.color)
                        }
                        Text(site.name)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Color.white.opacity(0.3), lineWidth: 1))
        .rotation3DEffect(.degrees(6), axis: (x: 1, y: 0, z: 0))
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
                }
            }

            if appState.environmentMode == .ar {
                HStack {
                    Image(systemName: "circle.lefthalf.filled")
                        .foregroundColor(.white.opacity(0.8))
                    Slider(value: $appState.immersionDim, in: 0...0.85)
                        .tint(.cyan)
                }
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
                .disabled(!appState.canGoBack)

                Button {
                    appState.reloadTrigger &+= 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }

                Button {
                    appState.forwardTrigger &+= 1
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .disabled(!appState.canGoForward)
            }
            .foregroundColor(.white)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.28), lineWidth: 1))
    }

    private var minimalFloatingDock: some View {
        HStack(spacing: 10) {
            dockButton(icon: "square.grid.2x2.fill", active: appState.showLauncher) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    appState.showLauncher.toggle()
                    appState.showQuickSettings = false
                }
            }

            dockButton(icon: "magnifyingglass", active: appState.showAddressBar) {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.showAddressBar.toggle()
                }
            }

            dockButton(icon: "square.on.square", active: appState.showTabStrip) {
                withAnimation(.easeOut(duration: 0.2)) {
                    appState.showTabStrip.toggle()
                }
            }

            dockButton(icon: "scope", active: false) {
                appState.recenter()
            }

            dockButton(icon: appState.isPinned ? "pin.fill" : "pin.slash", active: appState.isPinned) {
                appState.isPinned.toggle()
            }

            dockButton(icon: "hand.raised.fill", active: appState.handTrackingEnabled) {
                appState.handTrackingEnabled.toggle()
            }

            dockButton(icon: "slider.horizontal.3", active: appState.showQuickSettings) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                    appState.showQuickSettings.toggle()
                    appState.showLauncher = false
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
                .frame(width: 36, height: 36)
                .background(active ? Color.white : Color.white.opacity(0.12), in: Circle())
        }
    }
}