import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var pose = SpatialPose()
    @State private var reloadTriggers: [UUID: Int] = [:]
    @State private var backTriggers: [UUID: Int] = [:]
    @FocusState private var urlFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let baseW: CGFloat = isLandscape ? min(geo.size.width * 0.68, 590) : min(geo.size.width * 0.9, 360)
            let baseH: CGFloat = baseW * (9.0 / 16.0)

            ZStack {
                // Layer 1: ARKit world-locked tracking & passthrough
                ARCameraView(
                    pose: $pose,
                    recenterTrigger: state.recenterTrigger,
                    isPinned: state.isPinned,
                    baseWidth: baseW
                )
                .ignoresSafeArea()

                // Layer 2: Environment isolation (AR Dim / Black / Cinema)
                environmentOverlay
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                // Layer 3: Active Spatial 3D Floating Chrome Windows
                if pose.inFront {
                    ForEach($state.tabs) { $tab in
                        if tab.id == state.activeTabID || state.showTabStrip {
                            spatialWindow(tab: $tab, baseW: baseW, baseH: baseH)
                                .zIndex(state.activeTabID == tab.id ? 10 : 1)
                        }
                    }
                }

                // Layer 4: Prism-style Sleek Top URL Bar & Bottom Dock
                VStack(spacing: 8) {
                    prismTopBar
                    if state.showTabStrip { tabStripBar }
                    if state.showQuickSettings { quickSettingsPanel }
                    Spacer()
                    prismBottomDock
                }
                .padding(.top, isLandscape ? 14 : 48)
                .padding(.bottom, isLandscape ? 14 : 26)
                .padding(.horizontal, 18)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var environmentOverlay: some View {
        switch state.environmentMode {
        case .passthrough:
            Color.black.opacity(state.immersionDim)
        case .blackout:
            Color.black
        case .cinema:
            ZStack {
                Color.black
                RadialGradient(
                    colors: [Color.indigo.opacity(0.32), Color.black.opacity(0.96)],
                    center: .center,
                    startRadius: 50,
                    endRadius: 520
                )
            }
        }
    }

    private func spatialWindow(tab: Binding<BrowserTab>, baseW: CGFloat, baseH: CGFloat) -> some View {
        let id = tab.wrappedValue.id
        let isActive = state.activeTabID == id
        let reload = reloadTriggers[id] ?? 0
        let back = backTriggers[id] ?? 0

        return FloatingWebView(
            urlString: tab.wrappedValue.urlString,
            reloadTrigger: reload,
            backTrigger: back,
            onURLChanged: { newURL in
                if state.activeTabID == id && !urlFocused {
                    state.urlBarText = newURL
                }
            }
        )
        .frame(width: baseW * tab.wrappedValue.scaleMultiplier, height: baseH * tab.wrappedValue.scaleMultiplier)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isActive ? Color.white.opacity(0.55) : Color.white.opacity(0.2), lineWidth: 1.2)
        )
        .shadow(color: .black.opacity(0.55), radius: 26, x: 0, y: 12)
        .scaleEffect(pose.scale)
        .rotation3DEffect(.degrees(pose.yawDegrees), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
        .rotation3DEffect(.degrees(pose.pitchDegrees), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
        .position(
            x: pose.center.x + tab.wrappedValue.offset.width,
            y: pose.center.y + tab.wrappedValue.offset.height
        )
    }

    private var prismTopBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundColor(.white.opacity(0.7))

            TextField("Search or enter URL...", text: $state.urlBarText)
                .font(.callout)
                .foregroundColor(.white)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($urlFocused)
                .onSubmit {
                    state.navigateActiveTab(to: state.urlBarText)
                }

            Button {
                if let id = state.activeTabID {
                    reloadTriggers[id] = (reloadTriggers[id] ?? 0) + 1
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.22), lineWidth: 0.8))
    }

    private var tabStripBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.tabs) { tab in
                    HStack(spacing: 6) {
                        Button {
                            state.activeTabID = tab.id
                            state.urlBarText = tab.urlString
                        } label: {
                            Text(tab.title)
                                .font(.caption.weight(.semibold))
                        }
                        if state.tabs.count > 1 {
                            Button {
                                state.closeTab(tab.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .opacity(0.7)
                            }
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(state.activeTabID == tab.id ? Color.white.opacity(0.28) : Color.black.opacity(0.45), in: Capsule())
                }

                Button {
                    state.addTab(title: "YouTube", url: "https://www.youtube.com")
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private var quickSettingsPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(EnvironmentMode.allCases) { mode in
                    Button {
                        state.environmentMode = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode.icon)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(state.environmentMode == mode ? Color.white.opacity(0.3) : Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            if state.environmentMode == .passthrough {
                HStack {
                    Image(systemName: "circle.lefthalf.filled")
                    Slider(value: $state.immersionDim, in: 0...0.95)
                }
            }
            HStack {
                Image(systemName: "sun.max.fill")
                Slider(value: Binding(get: { state.brightness }, set: { state.updateBrightness($0) }), in: 0.05...1.0)
            }
            HStack {
                Image(systemName: "speaker.wave.2.fill")
                SystemVolumeSlider().frame(height: 22)
            }
        }
        .foregroundColor(.white)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.2), lineWidth: 1))
        .frame(maxWidth: 420)
    }

    private var prismBottomDock: some View {
        HStack(spacing: 22) {
            dockButton(title: "Back", icon: "chevron.left") {
                if let id = state.activeTabID {
                    backTriggers[id] = (backTriggers[id] ?? 0) + 1
                }
            }
            dockButton(title: "Tabs", icon: "square.on.square") {
                withAnimation(.easeInOut(duration: 0.2)) { state.showTabStrip.toggle() }
            }
            dockButton(title: "Recenter", icon: "scope") {
                state.recenterTrigger += 1
            }
            dockButton(title: state.isPinned ? "Pinned" : "Follow", icon: state.isPinned ? "pin.fill" : "pin.slash") {
                state.isPinned.toggle()
            }
            dockButton(title: "Scene", icon: "slider.horizontal.3") {
                withAnimation(.easeInOut(duration: 0.2)) { state.showQuickSettings.toggle() }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.8))
    }

    private func dockButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(.white)
        }
    }
}
