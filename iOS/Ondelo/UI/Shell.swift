import SwiftUI

// The Android app's floating chrome (`FloatingBottomBar`, `PlayerDock`): an
// icon-only glass tab bar at the foot of the screen with the mini player
// floating just above it, both inset from the screen's edges.

/// Height the floating bars take from the bottom of every page, so content
/// can scroll clear of them.
enum FloatingBars {
    static let tabBarHeight: CGFloat = 56
    static let topTabBarHeight: CGFloat = 44
    static let topInset: CGFloat = 52
    static let miniPlayerHeight: CGFloat = 56
    static let gap: CGFloat = 8
    static let lift: CGFloat = 6

    @MainActor static func inset(hasMiniPlayer: Bool, tabBarAtTop: Bool = false) -> CGFloat {
        if tabBarAtTop {
            return hasMiniPlayer ? (miniPlayerHeight + lift + 12) : 0
        }
        return tabBarHeight + lift + 8 + (hasMiniPlayer ? miniPlayerHeight + gap : 0)
    }
}

struct FloatingTabBar: View {
    @Binding var selection: AppTab
    var onReselect: (AppTab) -> Void = { _ in }
    @Namespace private var pill

    private let tabs: [(AppTab, String, String)] = [
        (.home, "house.fill", "Home"),
        (.explore, "square.grid.2x2.fill", "New"),
        (.library, "square.stack.fill", "Library"),
        (.search, "magnifyingglass", "Search"),
    ]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 6) {
                ForEach(tabs, id: \.0) { tab, icon, label in
                    let selected = selection == tab
                    Button {
                        if selected { onReselect(tab) }
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { selection = tab }
                    } label: {
                        Image(systemName: icon)
                            .font(.system(size: 21, weight: .semibold))
                            .scaleEffect(selected ? 1.08 : 1)
                            .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.62))
                            .frame(maxWidth: .infinity)
                            .frame(height: FloatingBars.tabBarHeight - 8)
                            .background {
                                if selected {
                                    Capsule().fill(Color.primary.opacity(0.16))
                                        .matchedGeometryEffect(id: "tab", in: pill)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(LocalizedStringKey(label)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(4)
            .glass(Capsule())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        let width = geo.size.width - 8
                        guard width > 0 else { return }
                        let rel = min(max((value.location.x - 4) / width, 0), 0.9999)
                        let idx = Int(rel * CGFloat(tabs.count))
                        let target = tabs[idx].0
                        if target != selection {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                                selection = target
                            }
                        }
                    }
            )
            .sensoryFeedback(.selection, trigger: selection)
        }
        .frame(height: FloatingBars.tabBarHeight)
    }
}

/// The bar that stands for the player while it's closed (Android `PlayerDock`).
struct MiniPlayer: View {
    @Environment(PlayerController.self) private var player
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 10) {
                ArtworkView(url: song.artwork(120), localFile: song.offlineArtwork, cornerRadius: 8)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title).type(.titleMedium).lineLimit(1)
                    Text(song.artist).type(.bodyMedium).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // VoiceOver: the song reads as one button that opens the player.
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens Now Playing")
                .accessibilityAction { navigation.showNowPlaying = true }
                HStack(spacing: 8) {
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.system(size: 20))
                            .frame(width: 40, height: 40)
                    }
                    .disabled(!player.hasNext)
                    .accessibilityLabel("Next")
                    Button { player.togglePlayPause() } label: {
                        Group {
                            if player.isBuffering && !player.isPlaying {
                                OndeloLoadingMark(size: 22)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 24))
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .frame(width: 40, height: 40)
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(height: FloatingBars.miniPlayerHeight)
            .background(alignment: .leading) {
                // How far through the song, as a neutral wash (matching Android MiniPlayer).
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.primary.opacity(player.isBuffering && !player.isPlaying ? 0.08 : 0.14))
                        .frame(width: player.duration > 0 ? geo.size.width * min(1, player.currentTime / player.duration) : 0)
                        .animation(.linear(duration: 0.25), value: player.currentTime)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .glass(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture { navigation.showNowPlaying = true }
            .gesture(DragGesture(minimumDistance: 20).onEnded { value in
                if value.translation.height < -30 { navigation.showNowPlaying = true }
                else if value.translation.width < -50 { player.next() }
                else if value.translation.width > 50 { player.previous() }
            })
            .contextMenu { SongMenuItems(song: song) }
        }
    }
}

/// Compact glass tab bar centered at the top on iPadOS (Proposal B).
struct TopFloatingTabBar: View {
    @Binding var selection: AppTab
    var onReselect: (AppTab) -> Void = { _ in }
    @Namespace private var pill

    private let tabs: [(AppTab, String, String)] = [
        (.home, "house.fill", "Home"),
        (.explore, "square.grid.2x2.fill", "New"),
        (.library, "square.stack.fill", "Library"),
        (.search, "magnifyingglass", "Search"),
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.0) { tab, icon, label in
                let selected = selection == tab
                Button {
                    if selected { onReselect(tab) }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { selection = tab }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                        Text(LocalizedStringKey(label))
                            .font(.inter(13, .semibold))
                    }
                    .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.62))
                    .padding(.horizontal, 16)
                    .frame(height: FloatingBars.topTabBarHeight - 8)
                    .background {
                        if selected {
                            Capsule().fill(Color.primary.opacity(0.16))
                                .matchedGeometryEffect(id: "topTab", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(label)))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(height: FloatingBars.topTabBarHeight)
        .glass(Capsule())
        .sensoryFeedback(.selection, trigger: selection)
    }
}

struct TopFloatingTabBarOverlay: View {
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TopFloatingTabBar(selection: $navigation.tab) { tab in
            navigation.paths[tab] = NavigationPath()
            if tab == .search { navigation.searchFocusTick += 1 }
        }
        .padding(.top, 6)
    }
}

/// The mini player over the tab bar, pinned to the foot of the window.
/// On iPad (`horizontalSizeClass == .regular`), the tab bar lives at the top,
/// so only the floating MiniPlayer appears at the bottom when a track is loaded.
struct FloatingBarsOverlay: View {
    @Environment(NavigationModel.self) private var navigation
    @Environment(PlayerController.self) private var player
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        @Bindable var navigation = navigation
        let tabBarAtTop = horizontalSizeClass == .regular
        if !tabBarAtTop || player.currentSong != nil {
            VStack(spacing: FloatingBars.gap) {
                if player.currentSong != nil {
                    MiniPlayer()
                        .padding(.horizontal, 19)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !tabBarAtTop {
                    FloatingTabBar(selection: $navigation.tab) { tab in
                        navigation.paths[tab] = NavigationPath()
                        if tab == .search { navigation.searchFocusTick += 1 }
                    }
                    .padding(.horizontal, 19)
                }
            }
            .frame(maxWidth: 440)
            .padding(.bottom, FloatingBars.lift)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.currentSong == nil)
        }
    }
}
