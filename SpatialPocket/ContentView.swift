import SwiftUI

struct ContentView: View {
    @StateObject private var state = AppState()

    var body: some View {
        ZStack {
            SpatialARView(state: state)
                .ignoresSafeArea()
                .clipped()
        }
        .onChange(of: state.brightness) { v in UIScreen.main.brightness = CGFloat(v) }
    }
}