import SwiftUI

/// The window: sidebar, page, the lyrics or queue drawer, the floating player
/// bar, and the full player over all of it.
struct RootView: View {
    @Environment(NavigationModel.self) private var navigation
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    #if DEBUG
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var debugLogin = false
    #endif
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var sidebarWidth: CGFloat = 0

    var body: some View {
        ZStack {
            NavigationSplitView(columnVisibility: $columns) {
                Sidebar()
            } detail: {
                page
                    .background(Color.sonoraBackground.ignoresSafeArea())
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("window")).minX } action: { sidebarWidth = max($0, 0) }
            }
            .toolbar(navigation.showNowPlaying ? .hidden : .automatic, for: .windowToolbar)
            .covered(navigation.showNowPlaying)

            floating.covered(navigation.showNowPlaying)

            if navigation.showNowPlaying {
                FullPlayerView().transition(.move(edge: .bottom))
            }
            if !settings.onboardingDone {
                OnboardingView().environment(\.colorScheme, .dark).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(.named("window"))
        .formStyle(.grouped)
        .appSheets(active: true)
        .overlay(alignment: .top) { errorBanner }
        .animation(.smooth(duration: 0.35), value: navigation.showNowPlaying)
        .animation(.smooth(duration: 0.3), value: player.currentSong == nil)
        .animation(.smooth, value: player.errorMessage)
        .onOpenURL { DeepLinks.handle($0, navigation: navigation, player: player) }
        .onAppear { SpaceBarMonitor.start() }
        // A search field under the full player would go on taking what's typed.
        .onChange(of: navigation.showNowPlaying) { _, shown in
            if shown { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        #if DEBUG
        .task {
            await DebugLaunch.run(navigation: navigation, player: player) { name in
                switch name {
                case "settings": openSettings()
                case "login": debugLogin = true
                default: openWindow(id: name)
                }
            }
        }
        .sheet(isPresented: $debugLogin) { LoginView().frame(width: 520, height: 680) }
        #endif
    }

    /// The player bar and the lyrics or queue panel. Over the split view rather than in it: a page
    /// opened from another one is drawn on top of anything beside the navigation stack.
    private var floating: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear.allowsHitTesting(false)
            if player.currentSong != nil {
                if let drawer = navigation.drawer {
                    DrawerPanel(drawer: drawer, underToolbar: navigation.place.hasButtons)
                        .padding(.bottom, PlayerBar.height)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                PlayerBar()
                    .frame(maxWidth: .infinity)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.leading, sidebarWidth)
    }

    private var page: some View {
        NavigationStack(path: navigation.path) {
            Group {
                switch navigation.place.item {
                case .tab(.home): HomeView().defaultScrollAnchor(.top).navigationTitle("Home")
                case .tab(.explore): ExploreView().navigationTitle("Explore")
                case .tab(.library): LibraryView()
                case .tab(.search): SearchView().navigationTitle("Search")
                case .page(let route): RouteView(route: route)
                }
            }
            .modifier(PageChrome(hero: navigation.place.item.hasHero))
            .navigationDestination(for: Route.self) { RouteView(route: $0).modifier(PageChrome(hero: $0.hasHero)) }
        }
        .id("\(navigation.place.item.hashValue)-\(navigation.reloads)")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var errorBanner: some View {
        if let message = player.errorMessage {
            Text(message)
                .type(.bodyMedium)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glass(Capsule())
                .padding(.top, 12)
                .onTapGesture { player.dismissError() }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Dismisses this message")
                .accessibilityAction { player.dismissError() }
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(4))
                    player.dismissError()
                }
        }
    }
}

private extension Route {
    var hasHero: Bool { if case .browse = self { true } else { false } }
}

private extension Place {
    /// The page adds its own buttons at the right of the toolbar.
    var hasButtons: Bool {
        switch path.last.map(SidebarItem.page) ?? item {
        case .tab(let tab): tab == .library
        case .page(.browse(let item)): item.type != .artist
        case .page(.localPlaylist), .page(.history), .page(.accountLibrary): true
        default: false
        }
    }
}

private extension SidebarItem {
    var hasHero: Bool { if case .page(let route) = self { route.hasHero } else { false } }
}

/// Back and Forward on every page, in place of the stack's own back button.
private struct PageChrome: ViewModifier {
    /// The page's artwork runs up behind the toolbar.
    var hero: Bool
    @Environment(NavigationModel.self) private var navigation
    @Environment(PlayerController.self) private var player

    private var inset: CGFloat { navigation.drawer != nil && player.currentSong != nil ? DrawerPanel.width + DrawerPanel.margin : 0 }

    func body(content: Content) -> some View {
        content
            .environment(\.panelInset, inset)
            .safeAreaPadding(.trailing, inset)
            .safeAreaPadding(.bottom, player.currentSong != nil ? PlayerBar.height : 0)
            .navigationBarBackButtonHidden()
            .scrollContentBackground(.hidden)
            .background(Color.sonoraBackground.ignoresSafeArea())
            .modifier(ClearToolbar())
            .overlay {
                // What scrolls up fades out before it reaches the page's title.
                if !hero {
                    GeometryReader { geo in
                        let top = geo.safeAreaInsets.top
                        LinearGradient(stops: [.init(color: .sonoraBackground, location: 0), .init(color: .sonoraBackground.opacity(0.92), location: 0.6),
                                               .init(color: .sonoraBackground.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: top + 14)
                            .offset(y: -top)
                    }
                    .allowsHitTesting(false)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { navigation.back() } label: { Label("Back", systemImage: "chevron.left") }
                        .disabled(!navigation.canGoBack)
                    Button { navigation.forward() } label: { Label("Forward", systemImage: "chevron.right") }
                        .disabled(!navigation.canGoForward)
                }
            }
    }
}

/// macOS 26 fades content out under the toolbar by itself; earlier versions need the bar's own background.
private struct ClearToolbar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.toolbarBackground(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

private extension View {
    /// Out of reach of the pointer and VoiceOver while something covers the whole window.
    func covered(_ covered: Bool) -> some View {
        allowsHitTesting(!covered).accessibilityHidden(covered)
    }
}
