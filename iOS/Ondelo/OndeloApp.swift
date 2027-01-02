import SwiftUI

@main
struct SonoraApp: App {
    @UIApplicationDelegateAdaptor(SonoraAppDelegate.self) private var appDelegate
    @State private var player = PlayerController.shared
    @State private var library = LibraryStore.shared
    @State private var downloads = DownloadManager.shared
    @State private var settings = AppSettings.shared
    @State private var auth = AuthStore.shared
    @State private var navigation = NavigationModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(library)
                .environment(downloads)
                .environment(settings)
                .environment(auth)
                .environment(navigation)
                .tint(.primary)
                .preferredColorScheme(settings.theme.colorScheme)
        }
    }
}

enum AppTab: Hashable {
    case home, explore, library, search
}

/// Which tab is showing, each tab's navigation path, and app-wide sheets.
@Observable
@MainActor
final class NavigationModel {
    var tab: AppTab = .home
    var paths: [AppTab: NavigationPath] = [.home: NavigationPath(), .explore: NavigationPath(),
                                           .library: NavigationPath(), .search: NavigationPath()]
    var showNowPlaying = false
    var playlistPickerSongs: [Song]?
    var songInfo: Song?
    /// A query the Search tab should run as soon as it's showing (deep links).
    var searchRequest: String?
    /// Bumped when Search is tapped while already selected to bring up the keyboard.
    var searchFocusTick = 0

    func path(_ tab: AppTab) -> Binding<NavigationPath> {
        Binding(get: { self.paths[tab] ?? NavigationPath() }, set: { self.paths[tab] = $0 })
    }

    /// Pushes [route] on the visible tab, closing Now Playing if it's up.
    func open(_ route: Route) {
        showNowPlaying = false
        paths[tab, default: NavigationPath()].append(route)
    }
}

struct RootView: View {
    @Environment(NavigationModel.self) private var navigation
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var useTopTabBar: Bool { horizontalSizeClass == .regular }

    var body: some View {
        @Bindable var navigation = navigation
        ZStack {
            tabStack(.home) { HomeView() }
            tabStack(.explore) { ExploreView() }
            tabStack(.library) { LibraryView() }
            tabStack(.search) { SearchView() }
        }
        .overlay(alignment: .top) {
            if useTopTabBar {
                TopFloatingTabBarOverlay()
            }
        }
        .overlay(alignment: .bottom) { FloatingBarsOverlay() }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(isPresented: $navigation.showNowPlaying) {
            NowPlayingView()
        }
        .appSheets(active: !navigation.showNowPlaying)
        .fullScreenCover(isPresented: Binding(get: { !settings.onboardingDone }, set: { _ in })) {
            OnboardingView()
        }
        .overlay(alignment: .top) {
            if let message = player.errorMessage {
                Text(message)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, useTopTabBar ? FloatingBars.topInset + 6 : 8)
                    .onTapGesture { player.dismissError() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Dismisses this message")
                    .accessibilityAction { player.dismissError() }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        player.dismissError()
                    }
            }
        }
        .animation(.spring, value: player.errorMessage)
        .onOpenURL { DeepLinks.handle($0, navigation: navigation, player: player) }
        #if DEBUG
        .task { await debugAutoplay() }
        #endif
    }

    /// One tab: its own navigation stack kept alive in a `ZStack` (avoiding
    /// iPadOS 18/26's ghost `TabView` top bar behind our floating pill), with
    /// safe-area room for the floating chrome.
    private func tabStack<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let active = navigation.tab == tab
        return NavigationStack(path: navigation.path(tab)) {
            content()
                .safeAreaInset(edge: .top, spacing: 0) {
                    if useTopTabBar && tab == .search {
                        Color.clear.frame(height: FloatingBars.topInset)
                    }
                }
                .sonoraDestinations()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: FloatingBars.inset(hasMiniPlayer: player.currentSong != nil, tabBarAtTop: useTopTabBar))
        }
        .opacity(active ? 1 : 0)
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
        .zIndex(active ? 1 : 0)
    }

    #if DEBUG
    /// `-SonoraDebugPlay <query>` searches and plays the first song — lets the
    /// playback path be exercised from `simctl launch` without driving the UI.
    private func debugAutoplay() async {
        let defaults = UserDefaults.standard
        if let link = defaults.string(forKey: "SonoraDebugURL"), let url = URL(string: link) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            DeepLinks.handle(url, navigation: navigation, player: player)
        } else {
            guard let query = defaults.string(forKey: "SonoraDebugPlay"),
                  let page = try? await MusicRepository.search(query, filter: .songs),
                  case .song(let song)? = page.results.first else { return }
            if defaults.bool(forKey: "SonoraDebugDownload") {
                let started = Date()
                DownloadManager.shared.download([song])
                while DownloadManager.shared.state(of: song) != nil {
                    if case .failed = DownloadManager.shared.state(of: song) { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                playbackLog.error("debug download finished=\(DownloadManager.shared.isDownloaded(song)) in \(Date().timeIntervalSince(started))s size=\(DownloadManager.shared.totalBytes)")
            }
            player.startRadio(song)
            navigation.showNowPlaying = true
        }
        for _ in 0..<50 where player.currentSong == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        if let pane = defaults.string(forKey: "SonoraDebugPane") {
            try? await Task.sleep(nanoseconds: 800_000_000)
            if pane == "closed" {
                navigation.showNowPlaying = false
            } else if pane == "info" {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                navigation.songInfo = player.currentSong
            } else {
                NotificationCenter.default.post(name: .init("SonoraDebugPane"), object: pane)
            }
        }
        let seek = defaults.double(forKey: "SonoraDebugSeek")
        if seek > 0 {
            while player.duration <= 0 { try? await Task.sleep(nanoseconds: 300_000_000) }
            player.seek(to: seek)
        }
        if defaults.bool(forKey: "SonoraDebugSing") {
            while player.currentFileURL == nil { try? await Task.sleep(nanoseconds: 300_000_000) }
            if let song = player.currentSong { VocalSeparator.shared.toggle(song) }
        }
        // Debug chord analysis removed in public build
    }
    #endif
}
