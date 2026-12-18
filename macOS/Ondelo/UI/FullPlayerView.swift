import SwiftUI

/// The full-window player (`DesktopNowPlayingView`): artwork and transport on
/// the left; lyrics or the queue on the right.
struct FullPlayerView: View {
    enum Pane: String, CaseIterable { case none, lyrics, queue }

    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(NavigationModel.self) private var navigation
    @AppStorage("fullPlayerPane") private var pane: Pane = .lyrics
    /// Shared by the lyrics and the buttons over them, so both end on the same line.
    private static let edge: CGFloat = 48
    private static let top: CGFloat = 14
    private var motion: ArtworkVideoCenter { .shared }

    private var video: URL? {
        motion.songId == player.currentSong?.videoId ? (motion.square ?? motion.tall) : nil
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                deck(art: min(geo.size.width * (pane == .none ? 0.5 : 0.36), geo.size.height - 330, 620))
                    .frame(maxWidth: .infinity)
                if pane != .none {
                    Group {
                        if pane == .lyrics {
                            VStack(spacing: 10) {
                                LyricsToolbar()
                                LyricsView()
                            }
                        } else {
                            QueuePanel().padding(.horizontal, -8).padding(.top, 48)
                        }
                    }
                    .padding(.trailing, Self.edge)
                    .padding(.top, Self.top)
                    .padding(.bottom, 24)
                    .frame(width: geo.size.width * 0.52)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .overlay(alignment: .topTrailing) { topButtons }
        .background { LiveArtworkBackdrop() }
        .background { PointerShield().ignoresSafeArea() }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onExitCommand { navigation.showNowPlaying = false }
        .animation(.smooth(duration: 0.35), value: pane)
    }

    private var topButtons: some View {
        HStack(spacing: 10) {
            GlassDiscButton(systemImage: "quote.bubble.fill", active: pane == .lyrics) { pane = pane == .lyrics ? .none : .lyrics }
                .named("Lyrics")
            GlassDiscButton(systemImage: "list.bullet", active: pane == .queue) { pane = pane == .queue ? .none : .queue }
                .named("Queue")
            GlassDiscButton(systemImage: "chevron.down", active: false) { navigation.showNowPlaying = false }
                .named("Close Now Playing")
        }
        .padding(.trailing, Self.edge)
        .padding(.top, Self.top)
    }

    private func deck(art size: CGFloat) -> some View {
        let side = max(size, 180)
        return VStack(spacing: 20) {
            ZStack {
                ArtworkView(url: player.currentSong?.artwork(1200), localFile: player.currentSong?.offlineArtwork, cornerRadius: 16)
                if let video {
                    FullScreenArtworkVideo(url: video, isPlaying: player.isPlaying)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.4), radius: 30, y: 14)

            if let song = player.currentSong {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).type(.headlineMedium)
                        Text(song.artist).font(.inter(16, .medium)).foregroundStyle(.white.opacity(0.65))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    GlassDiscButton(systemImage: library.isLiked(song) ? "heart.fill" : "heart", active: library.isLiked(song)) {
                        library.toggleLike(song)
                    }
                    .named("Like")
                    Menu {
                        SongMenuItems(song: song)
                        Divider()
                        PlayerExtrasMenu()
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 42, height: 42)
                            .glass(Circle(), tint: .white.opacity(0.06))
                    }
                    .customLabelMenu()
                    .named("More")
                }
                .contextMenu { SongMenuItems(song: song) }
            }
            PlayerScrubber()
            TransportRow(showsVolume: true)
        }
        .frame(width: max(side, 320))
    }
}

/// Takes the clicks and scrolls that miss every button. Artwork doesn't, so they'd reach the page behind it.
private struct PointerShield: NSViewRepresentable {
    final class Shield: NSView {
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
    }

    func makeNSView(context: Context) -> Shield { Shield() }
    func updateNSView(_ view: Shield, context: Context) {}
}
