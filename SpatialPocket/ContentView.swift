import SwiftUI

struct ContentView: View {
    @StateObject private var state = AppState()

    var body: some View {
        ZStack {
            SpatialARView(state: state)
                .ignoresSafeArea()
                .clipped()

            if state.showGlassKeyboard {
                VStack {
                    Spacer()
                    GlassKeyboardView(
                        text: $state.urlInput,
                        onGo: { state.navigateActive(to: state.urlInput) },
                        onClose: { state.showGlassKeyboard = false }
                    )
                    .frame(maxWidth: 560)
                    .padding(.bottom, 18)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if state.isVRMode { vrControls }
        }
        .animation(.easeInOut(duration: 0.22), value: state.showGlassKeyboard)
        .onChange(of: state.brightness) { v in UIScreen.main.brightness = CGFloat(v) }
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
            .overlay(Capsule().stroke(
                LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .padding(.bottom, 12)
        }
    }
}