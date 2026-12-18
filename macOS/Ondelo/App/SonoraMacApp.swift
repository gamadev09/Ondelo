import SwiftUI

@main
struct SonoraMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var navigation = NavigationModel()
    @AppStorage("menuBarPlayer") private var menuBarPlayer = true

    var body: some Scene {
        // One window: a second one would only mirror the same player.
        Window("Sonora", id: "main") {
            RootView()
                .environment(navigation)
                .sonoraEnvironment()
                .frame(minWidth: 940, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { SonoraCommands(navigation: navigation) }

        Window("Mini Player", id: "mini") {
            MiniPlayer()
                .background(FloatingWindow())
                .environment(navigation)
                .sonoraEnvironment()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.topTrailing)

        MenuBarExtra(isInserted: $menuBarPlayer) {
            MiniPlayer(artSize: 220)
                .environment(navigation)
                .sonoraEnvironment()
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsWindow()
            .environment(navigation)
            .sonoraEnvironment()
            .formStyle(.grouped)
            .frame(width: 560, height: 620)
        }
    }
}

extension View {
    /// The app-wide stores every screen reads.
    @MainActor
    func sonoraEnvironment() -> some View {
        environment(PlayerController.shared)
            .environment(LibraryStore.shared)
            .environment(DownloadManager.shared)
            .environment(AppSettings.shared)
            .environment(AuthStore.shared)
            .tint(.sonoraAccent)
            .toggleStyle(SonoraSwitch())
            .preferredColorScheme(AppSettings.shared.theme.colorScheme)
    }
}
