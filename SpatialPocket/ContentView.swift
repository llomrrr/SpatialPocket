import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var projectedPoint: CGPoint = CGPoint(x: 200, y: 380)
    @State private var isInFrontOfCamera: Bool = true
    @State private var reloadTriggers: [UUID: Int] = [:]

    var body: some View {
        ZStack {
            // 1. ARKit Camera & World Anchor Layer (always running for head/space tracking)
            ARCameraView(
                projectedPoint: $projectedPoint,
                isInFrontOfCamera: $isInFrontOfCamera,
                recenterTrigger: state.recenterTrigger,
                isPinned: state.isPinned,
                cameraActive: state.environmentMode == .passthrough
            )
            .ignoresSafeArea()

            // 2. Environment Isolation Layer (AR Dim / Pure Black / Cinema Theater)
            environmentOverlay
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // 3. Floating Tabs (Hardware-accelerated native WKWebViews)
            if isInFrontOfCamera {
                ForEach($state.tabs) { $tab in
                    if tab.isVisible {
                        tabWindow(tab: $tab)
                            .zIndex(state.activeTabID == tab.id ? 10 : 1)
                    }
                }
            }

            // 4. Top Tab Strip + Environment Switcher
            VStack(spacing: 8) {
                topBar
                if state.showQuickSettings {
                    quickSettingsPanel
                }
                Spacer()
                bottomDock
            }
            .padding(.top, 52)
            .padding(.bottom, 28)
            .padding(.horizontal, 12)
        }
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
                    colors: [Color.indigo.opacity(0.35), Color.black.opacity(0.95)],
                    center: .center,
                    startRadius: 40,
                    endRadius: 420
                )
            }
        }
    }

    private func tabWindow(tab: Binding<BrowserTab>) -> some View {
        let id = tab.wrappedValue.id
        let isActive = state.activeTabID == id
        let reload = reloadTriggers[id] ?? 0

        return VStack(spacing: 0) {
            // Window Header (Drag handle)
            HStack(spacing: 10) {
                Button {
                    state.closeTab(id)
                } label: {
                    Circle().fill(.red.opacity(0.9)).frame(width: 11, height: 11)
                }

                Text(tab.wrappedValue.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()

                Button {
                    tab.wrappedValue.scale = max(0.65, tab.wrappedValue.scale - 0.12)
                } label: {
                    Image(systemName: "minus").font(.caption2).foregroundColor(.white.opacity(0.85))
                }

                Button {
                    tab.wrappedValue.scale = min(1.5, tab.wrappedValue.scale + 0.12)
                } label: {
                    Image(systemName: "plus").font(.caption2).foregroundColor(.white.opacity(0.85))
                }

                Button {
                    reloadTriggers[id] = reload + 1
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption2).foregroundColor(.white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            FloatingWebView(urlString: tab.wrappedValue.urlString, reloadTrigger: reload)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 310 * tab.wrappedValue.scale, height: 220 * tab.wrappedValue.scale)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isActive ? Color.white.opacity(0.7) : Color.white.opacity(0.25), lineWidth: isActive ? 1.6 : 1)
        )
        .shadow(color: .black.opacity(0.6), radius: 22, x: 0, y: 12)
        .position(
            x: projectedPoint.x + tab.wrappedValue.offset.width,
            y: projectedPoint.y + tab.wrappedValue.offset.height
        )
        .onTapGesture {
            state.activeTabID = id
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    state.activeTabID = id
                    tab.wrappedValue.offset = value.translation
                }
        )
    }

    private var topBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.tabs) { tab in
                    Button {
                        state.activeTabID = tab.id
                    } label: {
                        Text(tab.title)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(state.activeTabID == tab.id ? Color.white.opacity(0.28) : Color.black.opacity(0.45))
                            .clipShape(Capsule())
                    }
                }

                Button {
                    state.addTab(title: "YouTube", url: "https://m.youtube.com")
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.subheadline)
                        .padding(6)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private var quickSettingsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Environment Picker
            HStack(spacing: 8) {
                ForEach(EnvironmentMode.allCases) { mode in
                    Button {
                        state.environmentMode = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode.icon)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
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

            // Screen Brightness
            HStack {
                Image(systemName: "sun.max.fill")
                Slider(
                    value: Binding(
                        get: { state.brightness },
                        set: { state.updateBrightness($0) }
                    ),
                    in: 0.05...1.0
                )
            }

            // System Volume
            HStack {
                Image(systemName: "speaker.wave.2.fill")
                SystemVolumeSlider()
                    .frame(height: 24)
            }
        }
        .foregroundColor(.white)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.2), lineWidth: 1))
    }

    private var bottomDock: some View {
        HStack(spacing: 16) {
            Button {
                state.recenterTrigger += 1
            } label: {
                Image(systemName: "viewfinder")
            }

            Button {
                state.isPinned.toggle()
            } label: {
                Image(systemName: state.isPinned ? "pin.fill" : "pin.slash")
            }

            Button {
                state.addTab(title: "Google", url: "https://www.google.com")
            } label: {
                Image(systemName: "globe")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    state.showQuickSettings.toggle()
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .font(.system(size: 18, weight: .medium))
        .foregroundColor(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
    }
}
