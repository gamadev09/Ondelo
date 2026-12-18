import SwiftUI

/// Lyrics or the queue down the right side of the window (`DesktopRightDrawer`).
struct DrawerPanel: View {
    static let width: CGFloat = 360
    static let margin: CGFloat = 16
    var drawer: NavigationModel.Drawer
    /// Leaves the toolbar's right side free, on pages with buttons there.
    var underToolbar = false

    var body: some View {
        VStack(spacing: 8) {
            // No close button: up here it would be under the title bar, which takes the clicks.
            // The player bar's Lyrics and Queue buttons open and close the panel.
            Text(drawer == .lyrics ? "Lyrics" : "Queue").type(.titleLarge)
                .frame(maxWidth: .infinity, alignment: .leading)
            if drawer == .lyrics {
                LyricsToolbar()
                LyricsView()
            } else {
                // Less the list's own margin, to line up with the title.
                QueuePanel(titled: false).padding(.horizontal, -8)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background { LiveArtworkBackdrop() }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .padding(.trailing, Self.margin)
        .padding(.top, underToolbar ? 4 : 8)
        .padding(.bottom, 8)
        // Up beside the toolbar, level with the sidebar.
        .ignoresSafeArea(.container, edges: underToolbar ? [] : .top)
        .animation(.smooth(duration: 0.28), value: underToolbar)
    }
}

/// Options, Sing, romanization and translation, over the lyrics.
struct LyricsToolbar: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var showOptions = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                GlassDiscButton(systemImage: "slider.horizontal.3", active: false) { showOptions = true }.named("Lyrics Options")
                if let song = player.currentSong { SingDiscButton(song: song).named("Sing") }
                GlassDiscButton(text: "Aa", active: settings.showRomanization) {
                    settings.showRomanization.toggle()
                    player.refreshLyricsOverlay()
                }
                .named("Romanization")
                GlassDiscButton(systemImage: "translate", active: settings.showTranslation) {
                    settings.showTranslation.toggle()
                    player.refreshLyricsOverlay()
                }
                .named("Translation")
                Spacer(minLength: 0)
            }
            if let song = player.currentSong { VocalLevelBar(videoId: song.videoId) }
        }
        .sheet(isPresented: $showOptions) {
            LyricsOptionsSheet().formStyle(.grouped).frame(width: 460, height: 520)
        }
    }
}
