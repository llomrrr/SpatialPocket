import SwiftUI

@main
struct SpatialPocketApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .ignoresSafeArea()
        }
    }
}
