import SwiftUI

struct QuickSite: Identifiable {
    let id = UUID()
    let name: String
    let icon: String
    let color: Color
    let url: String
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var handTrackerUI = HandTracker()
    @State private var reloadTrigger: Int = 0
    @State private var backTrigger: Int = 0
    @State private var showLauncher: Bool = false
    @State private var showAddressBar: Bool = false
    @FocusState private var urlFocused: Bool

    private let quickSites: [QuickSite] = [
        QuickSite(name: "YouTube", icon: "play.rectangle.fill", color: .red, url: "https://www.youtube.com"),
        QuickSite(name: "DuckDuckGo", icon: "magnifyingglass", color: .orange, url: "https://duckduckgo.com"),
        QuickSite(name: "Google", icon: "globe", color: .blue, url: "https://www.google.com"),
        QuickSite(name: "Twitch", icon: "gamecontroller.fill", color: .purple, url: "https://www.twitch.tv"),
        QuickSite(name: "CrazyGames", icon: "arcade.stick.console.fill", color: .indigo, url: "https://www.crazygames.com"),
        QuickSite(name: "Wikipedia", icon: "book.closed.fill", color: .gray, url: "https://en.wikipedia.org"),
        QuickSite(name: "X", icon: "bubble.left.fill", color: .black, url: "https://x.com"),
        QuickSite(name: "Reddit", icon: "sparkles", color: .orange, url: "https://www.reddit.com")
    ]

    private var activeURL: String {
        if let idx = state.activeTabIndex { return state.tabs[idx].urlString }
        return "https://duckduckgo.com"
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                SpatialARView(
                    urlString: activeURL,
                    navigationToken: state.navigationToken,
                    reloadTrigger: reloadTrigger,
                    backTrigger: backTrigger,
                    recenterTrigger: state.recenterTrigger,
                    isPinned: state.isPinned,
                    handTrackingEnabled: state.handTrackingEnabled,
                    environmentMode: state.environmentMode,
                    immersionDim: state.immersionDim,
                    handTracker: handTrackerUI,
                    onURLChanged: { newURL in
                        if !urlFocused { state.syncCurrentURL(newURL) }
                    },
                    onOpenPalm: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            showLauncher.toggle()
                        }
                    }
                )
                .ignoresSafeArea()
                .zIndex(1)

                if state.handTrackingEnabled, handTrackerUI.isHandVisible, let pt = handTrackerUI.cursorPoint {
                    Circle()
                        .fill(handTrackerUI.isPinching ? Color.cyan : Color.white.opacity(0.92))
                        .frame(width: handTrackerUI.isPinching ? 22 : 14, height: handTrackerUI.isPinching ? 22 : 14)
                        .overlay(Circle().stroke(Color.cyan, lineWidth: 2))
                        .shadow(color: .cyan.opacity(0.85), radius: 12)
                        .position(pt)
                        .allowsHitTesting(false)
                        .zIndex(90)
                }

                VStack(spacing: 12) {
                    if showAddressBar {
                        addressBarPill
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if state.showTabStrip {
                        tabStripPill
                            .transition(.opacity)
                    }
                    Spacer()
                    if showLauncher {
                        appLauncherGrid
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                    if state.showQuickSettings {
                        quickSettingsGlassCard
                            .transition(.scale(scale: 0.95).combined(with: .opacity))
                    }
                    minimalFloatingDock
                }
                .padding(.top, isLandscape ? 14 : 50)
                .padding(.bottom, isLandscape ? 14 : 26)
                .padding(.horizontal, 18)
                .zIndex(100)
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    private var appLauncherGrid: some View {
        let columns = Array(repeating: GridItem(.fixed(64), spacing: 14), count: 4)
        return VStack(spacing: 12) {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(quickSites) { site in
                    Button {
                        state.addTab(title: site.name, url: site.url)
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            showLauncher = false
                        }
                    } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                Circle()
                                    .fill(site.color.gradient)
                                    .frame(width: 48, height: 48)
                                    .shadow(color: site.color.opacity(0.4), radius: 8, y: 4)
                                Image(systemName: site.icon)
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            Text(site.name)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.92))
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(.white.opacity(0.28), lineWidth: 0.9)
        )
        .rotation3DEffect(.degrees(8), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
    }

    private var addressBarPill: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundColor(.white.opacity(0.75))

            TextField("Search DuckDuckGo or URL...", text: $state.urlBarText)
                .font(.callout)
                .foregroundColor(.white)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($urlFocused)
                .onSubmit {
                    state.navigateActiveTab(to: state.urlBarText)
                    withAnimation { showAddressBar = false }
                }

            Button { reloadTrigger += 1 } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showAddressBar = false }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.callout)
                    .foregroundColor(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: 460)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.8))
    }

    private var tabStripPill: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.tabs) { tab in
                    HStack(spacing: 6) {
                        Button { state.switchToTab(tab) } label: {
                            Text(tab.title).font(.caption.weight(.semibold))
                        }
                        if state.tabs.count > 1 {
                            Button { state.closeTab(tab.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.7)
                            }
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(state.activeTabID == tab.id ? Color.white.opacity(0.28) : Color.black.opacity(0.35), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .frame(maxWidth: 460)
    }

    private var quickSettingsGlassCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(EnvironmentMode.allCases) { mode in
                    Button { state.environmentMode = mode } label: {
                        Label(mode.rawValue, systemImage: mode.icon)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(state.environmentMode == mode ? Color.white.opacity(0.32) : Color.white.opacity(0.08))
                            .clipShape(Capsule())
                    }
                }
            }
            if state.environmentMode == .passthrough {
                HStack(spacing: 10) {
                    Image(systemName: "circle.lefthalf.filled").font(.caption)
                    Slider(value: $state.immersionDim, in: 0...0.95)
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "sun.max.fill").font(.caption)
                Slider(value: Binding(get: { state.brightness }, set: { state.updateBrightness($0) }), in: 0.05...1.0)
            }
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill").font(.caption)
                SystemVolumeSlider().frame(height: 22)
            }
        }
        .foregroundColor(.white)
        .padding(14)
        .frame(maxWidth: 380)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.24), lineWidth: 0.8))
    }

    private var minimalFloatingDock: some View {
        HStack(spacing: 18) {
            pillIcon("chevron.left") { backTrigger += 1 }
            pillIcon("magnifyingglass", active: showAddressBar) {
                withAnimation(.easeInOut(duration: 0.2)) { showAddressBar.toggle() }
            }
            pillIcon("square.grid.2x2.fill", active: showLauncher) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    showLauncher.toggle()
                    state.showQuickSettings = false
                }
            }
            pillIcon("square.on.square", active: state.showTabStrip) {
                withAnimation(.easeInOut(duration: 0.2)) { state.showTabStrip.toggle() }
            }
            pillIcon("scope") { state.recenterTrigger += 1 }
            pillIcon(state.handTrackingEnabled ? "hand.raised.fill" : "hand.raised", active: state.handTrackingEnabled) {
                state.handTrackingEnabled.toggle()
            }
            pillIcon(state.isPinned ? "pin.fill" : "pin.slash", active: state.isPinned) {
                state.isPinned.toggle()
            }
            pillIcon("slider.horizontal.3", active: state.showQuickSettings) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    state.showQuickSettings.toggle()
                    showLauncher = false
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.26), lineWidth: 0.8))
        .rotation3DEffect(.degrees(6), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }

    private func pillIcon(_ name: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(active ? .cyan : .white.opacity(0.9))
                .frame(width: 28, height: 28)
        }
    }
}
