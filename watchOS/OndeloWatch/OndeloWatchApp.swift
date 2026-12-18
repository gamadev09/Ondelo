import SwiftUI

@main
struct OndeloWatchApp: App {
    @State private var session = WatchSessionManager.shared

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                WatchNowPlayingView()
                    .environment(session)
            }
            .onAppear { session.activate() }
        }
    }
}
