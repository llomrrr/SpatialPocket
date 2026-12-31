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
        }
        .animation(.easeInOut(duration: 0.22), value: state.showGlassKeyboard)
        .onChange(of: state.brightness) { v in UIScreen.main.brightness = CGFloat(v) }
    }
}