import SwiftUI

@main
struct GlocApp: App {
    @StateObject private var engine = LocationEngine()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}
