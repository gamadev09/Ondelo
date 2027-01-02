import AVKit
import SwiftUI

/// The full player, laid out as Android's (`NowPlayingScreen.kt`): a soft
/// backdrop in the artwork's colours; the sleeve with the title under it, or
/// lyrics or the queue under a title pill; and the same deck at the foot in
/// every mode — glass buttons, the scrubber, and one row of transport.
struct NowPlayingView: View {
    enum Pane { case artwork, lyrics, queue }

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var pane: Pane = .artwork
    @State private var dragOffset: CGFloat = 0
    /// Where the sleeve's artwork stops, from the top of the screen.
    @State private var artSeam: CGFloat = 0
    private var motion: ArtworkVideoCenter { .shared }

    var body: some View {
        let activeMotionVideo = motion.songId == player.currentSong?.videoId ? (motion.square ?? motion.tall) : nil
        ZStack {
            VStack(spacing: 0) {
                Group {
                    switch pane {
                    case .artwork:
                        SleeveView(
                            motionVideo: activeMotionVideo,
                            onOpenLyrics: { open(.lyrics) }
                        )
                    case .lyrics:
                        VStack(spacing: 0) {
                            TitlePill()
                            LyricsView()
                        }
                        .padding(.top, 24)
                    case .queue:
                        VStack(spacing: 0) {
                            TitlePill()
                            QueuePanel()
                        }
                        .padding(.top, 24)
                    }
                }
                .frame(maxHeight: .infinity)
                .transition(.opacity)
                PlayerDeck(pane: pane, onToggle: { open($0) })
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 4)
        }
        .background {
            LiveArtworkBackdrop(seam: pane == .artwork ? artSeam : 0)
        }
        .overlay(alignment: .top) {
            Capsule().fill(.white.opacity(0.55)).frame(width: 36, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityElement()
                .accessibilityLabel("Close Now Playing")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { dismiss() }
        }
        .offset(y: dragOffset)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .appSheets(active: true)
        .simultaneousGesture(dismissDrag)
        .onPreferenceChange(ArtSeamKey.self) { artSeam = $0 }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .init("SonoraDebugPane"))) { note in
            pane = (note.object as? String) == "queue" ? .queue : .lyrics
        }
        #endif
    }

    private func open(_ target: Pane) {
        withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.36)) { pane = pane == target ? .artwork : target }
    }

    /// Pulling the sleeve down closes the player.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard pane == .artwork, value.translation.height > 0,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                dragOffset = value.translation.height
            }
            .onEnded { value in
                if pane == .artwork, value.translation.height > 140 || value.predictedEndTranslation.height > 400 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.35)) { dragOffset = 0 }
                }
            }
    }
}

// MARK: - Sleeve

/// Artwork mode: full-bleed edge-to-edge cover dissolving into the backdrop,
/// with the title centred under it (matching Android).
private struct SleeveView: View {
    var motionVideo: URL? = nil
    var onOpenLyrics: () -> Void
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let artHeight = min(geo.size.height, geo.size.width)
                ZStack {
                    ArtworkView(
                        url: player.currentSong?.artwork(720),
                        localFile: player.currentSong?.offlineArtwork,
                        cornerRadius: 0
                    )
                    if settings.animatedCanvas, let motionVideo {
                        FullScreenArtworkVideo(url: motionVideo, isPlaying: player.isPlaying)
                    }
                }
                .frame(width: geo.size.width, height: artHeight)
                .clipped()
                .preference(key: ArtSeamKey.self, value: geo.frame(in: .global).minY + artHeight)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.10),
                            .init(color: .black, location: 0.78),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < -60 { player.next() } else if value.translation.width > 60 { player.previous() }
                })
            }
            .padding(.top, 26)
            .padding(.horizontal, -24)

            if let song = player.currentSong {
                VStack(spacing: 2) {
                    Text(song.title).font(.inter(18, .bold)).lineLimit(1)
                    Text(song.artist).font(.inter(15, .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    if settings.showNerdStats, let detail = player.audioFormat?.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.inter(11, .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                }
                .frame(minHeight: 60)
                .padding(.top, -10)
                .contextMenu { SongMenuItems(song: song) }
            }
            Spacer(minLength: 4)
        }
    }
}

// MARK: - Deck

/// The foot of the player, the same in every mode.
private struct PlayerDeck: View {
    var pane: NowPlayingView.Pane
    var onToggle: (NowPlayingView.Pane) -> Void
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            if pane == .artwork {
                CurrentLyricStrip { onToggle(.lyrics) }
                    .frame(height: 30)
            }
            if pane == .lyrics, let song = player.currentSong {
                VocalLevelBar(videoId: song.videoId)
            }
            Spacer().frame(height: 10)
            GlassActionRow(pane: pane, onToggle: onToggle)
            Spacer().frame(height: 14)
            PlayerScrubber()
            Spacer().frame(height: 16)
            TransportRow()
            Spacer().frame(height: 12)
        }
    }
}

/// The line being sung, one line, above the buttons (Android `CurrentLyricStrip`).
private struct CurrentLyricStrip: View {
    var onTap: () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        let text: String? = {
            guard let lyrics = player.lyrics, lyrics.isSynced else { return nil }
            let ms = Int(player.currentTime * 1000) + 250
            return lyrics.lines.last { ($0.timeMs ?? 0) <= ms && !$0.isGap }?.text
        }()
        Text(text ?? " ")
            .font(.inter(16, .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Shows the lyrics")
            .accessibilityAction { onTap() }
            .animation(.easeInOut(duration: 0.25), value: text)
            .id(text)
            .transition(.opacity)
    }
}

/// Lyrics and queue discs at the ends; between them the like/more pill, or
/// the lyrics tools while lyrics are open.
private struct GlassActionRow: View {
    var pane: NowPlayingView.Pane
    var onToggle: (NowPlayingView.Pane) -> Void
    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @State private var showLyricsOptions = false

    private var mode: LyricsTranslation.Mode { LyricsTranslation.Mode(rawValue: settings.lyricsMode) ?? .original }

    var body: some View {
        HStack(spacing: 0) {
            GlassDiscButton(systemImage: "quote.bubble.fill", active: pane == .lyrics) { onToggle(.lyrics) }.named("Lyrics")
            ZStack {
                switch pane {
                case .artwork:
                    likeMorePill
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                case .lyrics:
                    lyricsTools
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                case .queue:
                    Color.clear.frame(height: 44)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.28), value: pane)
            GlassDiscButton(systemImage: "list.bullet", active: pane == .queue) { onToggle(.queue) }.named("Queue")
        }
        .frame(height: 56)
        .sheet(isPresented: $showLyricsOptions) { LyricsOptionsSheet().presentationDetents([.medium, .large]) }
    }

    @ViewBuilder private var likeMorePill: some View {
        if let song = player.currentSong {
            HStack(spacing: 16) {
                Button { library.toggleLike(song) } label: {
                    Image(systemName: library.isLiked(song) ? "checkmark" : "plus")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(library.isLiked(song) ? 1 : 0.88))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .sensoryFeedback(.impact, trigger: library.isLiked(song))
                .accessibilityLabel(library.isLiked(song) ? "Liked" : "Like")
                .accessibilityAddTraits(library.isLiked(song) ? .isSelected : [])
                Menu {
                    SongMenuItems(song: song)
                    Divider()
                    PlayerExtrasMenu()
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 44, height: 44)
                }
                .tint(.white)
                .accessibilityLabel("More")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glass(Capsule(), tint: .white.opacity(0.08))
        }
    }

    private var lyricsTools: some View {
        HStack(spacing: 0) {
            GlassDiscButton(systemImage: "slider.horizontal.3", active: false) { showLyricsOptions = true }.named("Lyrics Options")
                .frame(maxWidth: .infinity)
            Group {
                if let song = player.currentSong { SingDiscButton(song: song).named("Sing") }
            }
            .frame(maxWidth: .infinity)
            GlassDiscButton(text: "Aa", active: settings.showRomanization) {
                settings.showRomanization.toggle()
                player.refreshLyricsOverlay()
            }
            .named("Romanization")
            .frame(maxWidth: .infinity)
            GlassDiscButton(systemImage: "translate", active: settings.showTranslation) {
                settings.showTranslation.toggle()
                player.refreshLyricsOverlay()
            }
            .named("Translation")
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 4)
    }

    private func setMode(_ newMode: LyricsTranslation.Mode) {
        settings.lyricsMode = newMode.rawValue
        player.refreshLyricsOverlay()
    }
}

// MARK: - Transport

/// Output, previous, play, next and repeat in one row (Android
/// `SingleRowPlaybackControls`); holding repeat offers shuffle and autoplay.
private struct TransportRow: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack {
            AirPlayButton().frame(width: 48, height: 48)
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 28)).frame(width: 56, height: 56)
            }
            .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                ZStack {
                    if player.isBuffering && !player.isPlaying {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 38))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 62, height: 62)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: player.isPlaying)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 28)).frame(width: 56, height: 56)
            }
            .disabled(!player.hasNext)
            .accessibilityLabel("Next")
            Spacer()
            RepeatMenu()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}

/// Where the sleeve's artwork stops on screen, for the mesh backdrop's seam.
private struct ArtSeamKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
