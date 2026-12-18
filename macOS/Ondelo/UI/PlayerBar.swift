import SwiftUI

/// The floating glass player at the foot of the window (the Kotlin app's
/// `DesktopFloatingPlayerBar`): the song over its scrubber, the transport in
/// the exact middle, then menu, like, volume and the panels.
struct PlayerBar: View {
    /// With its margins.
    static let height: CGFloat = 86
    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        HStack(spacing: 18) {
            // The two sides share what's left equally, which keeps the transport centred.
            Group { if let song = player.currentSong { nowPlaying(song) } else { Color.clear } }
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                OutputButton()
                TransportControls(size: 17)
            }
            // The slider where there's room for it, its icon where there isn't.
            ViewThatFits(in: .horizontal) {
                trailing(slider: true)
                trailing(slider: false)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .frame(height: 66)
        // Liquid Glass, as on the iPhone. Darkened a little so white text holds over a bright cover,
        // and not interactive: the whole bar would swell with every press.
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous), tint: .black.opacity(0.28), interactive: false)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 1080)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 6)
    }

    private func nowPlaying(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { navigation.showNowPlaying = true } label: {
                ArtworkView(url: song.artwork(160), localFile: song.offlineArtwork, cornerRadius: 8)
                    .frame(width: 46, height: 46)
            }
            .help("Open Now Playing")
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Text(song.title).font(.inter(13, .semibold)))\(Text(song.artist.isEmpty ? "" : " – \(song.artist)").font(.inter(12)).foregroundStyle(.white.opacity(0.72)))")
                    .lineLimit(1)
                BarScrubber()
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 420, alignment: .leading)
        .draggable(song.videoId)
        .contextMenu { SongMenuItems(song: song) }
    }

    private func trailing(slider: Bool) -> some View {
        HStack(spacing: 8) {
            if let song = player.currentSong {
                Menu {
                    SongMenuItems(song: song)
                    Divider()
                    PlayerExtrasMenu()
                } label: { Image(systemName: "ellipsis") }
                    .customLabelMenu()
                    .frame(width: 30, height: 30)
                    .help("More")
                let liked = library.isLiked(song)
                BarButton(icon: liked ? "heart.fill" : "heart", label: liked ? "Remove From Liked" : "Like", active: liked) {
                    library.toggleLike(song)
                }
            }
            if slider { VolumeSlider().frame(width: 150).padding(.trailing, 6) } else { VolumeButton() }
            BarButton(icon: "quote.bubble", label: "Lyrics", active: navigation.drawer == .lyrics) { navigation.toggle(.lyrics) }
            BarButton(icon: "list.bullet", label: "Queue", active: navigation.drawer == .queue) { navigation.toggle(.queue) }
        }
    }
}

/// Previous, play, next, and the repeat menu.
struct TransportControls: View {
    var size: CGFloat
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(spacing: size * 0.5) {
            BarButton(icon: "backward.fill", label: "Previous Song", size: size) { player.previous() }
            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isBuffering && !player.isPlaying {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: size * 1.45))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: size * 2.3, height: size * 2.3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(player.isPlaying ? "Pause" : "Play")
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            BarButton(icon: "forward.fill", label: "Next Song", size: size) { player.next() }
                .disabled(!player.hasNext)
            RepeatMenu(size: size * 0.85, plain: true)
        }
    }
}

/// The iPhone's row, edge to edge: output, previous, play, next, repeat.
struct TransportRow: View {
    /// 1 is the full player's size.
    var scale: CGFloat = 1
    /// Puts the volume in the output list, for players with no slider of their own.
    var showsVolume = false
    @Environment(PlayerController.self) private var player

    var body: some View {
        // Pulled out by the room around each symbol, so the row ends where the scrubber does.
        HStack(spacing: 0) {
            OutputButton(size: 21 * scale, showsVolume: showsVolume)
                .padding(.leading, -5 * scale).frame(width: 42 * scale, alignment: .leading)
            Spacer(minLength: 0)
            BarButton(icon: "backward.fill", label: "Previous Song", size: 26 * scale) { player.previous() }
            Spacer(minLength: 0)
            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isBuffering && !player.isPlaying {
                        ProgressView().controlSize(scale < 1 ? .small : .regular)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 38 * scale))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 62 * scale, height: 62 * scale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(player.isPlaying ? "Pause" : "Play")
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer(minLength: 0)
            BarButton(icon: "forward.fill", label: "Next Song", size: 26 * scale) { player.next() }.disabled(!player.hasNext)
            Spacer(minLength: 0)
            RepeatMenu(size: 21 * scale)
                .padding(.trailing, -10 * scale).frame(width: 42 * scale, alignment: .trailing)
        }
    }
}

struct BarButton: View {
    var icon: String
    var label: LocalizedStringKey
    var active = false
    var size: CGFloat = 15
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.primary.opacity(enabled ? (hovering || active ? 1 : 0.7) : 0.3))
                .frame(width: max(size * 1.9, 30), height: max(size * 1.9, 30))
                .background(Circle().fill(.primary.opacity(active ? 0.18 : hovering && enabled ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Elapsed, a slim track that thickens under the pointer, and the length.
struct BarScrubber: View {
    @Environment(PlayerController.self) private var player
    @State private var target: Double?
    @State private var hovering = false

    var body: some View {
        let duration = max(player.duration, 1)
        let shown = target ?? min(player.currentTime, duration)
        HStack(spacing: 8) {
            Text(format(shown)).fixedSize().frame(minWidth: 26, alignment: .leading)
            SlimTrack(fraction: shown / duration, thick: hovering || target != nil) { fraction in
                target = fraction * duration
                player.isScrubbing = true
            } onEnd: {
                if let target { player.seek(to: target) }
                player.isScrubbing = false
                target = nil
            }
            .onHover { hovering = $0 }
            .accessibilityLabel("Position")
            .accessibilityValue(format(shown))
            .accessibilityAdjustableAction { player.seek(to: min(max(player.currentTime + ($0 == .increment ? 5 : -5), 0), duration)) }
            Text(format(player.duration)).fixedSize().frame(minWidth: 26, alignment: .trailing)
        }
        .font(.inter(10.5, .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.72))
    }

    private func format(_ seconds: Double) -> String {
        let s = seconds.isFinite ? Int(max(seconds, 0)) : 0
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct SlimTrack: View {
    var fraction: Double
    var thick: Bool
    var onChange: (Double) -> Void
    var onEnd: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule().fill(.primary.opacity(0.85))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
            .frame(height: thick ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(min(max($0.location.x / max(geo.size.width, 1), 0), 1)) }
                .onEnded { _ in onEnd() })
            .animation(.easeOut(duration: 0.15), value: thick)
        }
        .frame(height: 14)
        .accessibilityElement()
    }
}

/// The volume behind its icon, where there's no room for the slider.
private struct VolumeButton: View {
    @State private var open = false

    var body: some View {
        BarButton(icon: PlayerController.shared.outputVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                  label: "Volume", active: open, size: 14) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .top) {
                VolumeSlider().frame(width: 200).padding(.horizontal, 12).padding(.vertical, 10)
            }
    }
}

struct VolumeSlider: View {
    @Environment(PlayerController.self) private var player
    @State private var beforeMute = 1.0

    var body: some View {
        HStack(spacing: 4) {
            BarButton(icon: player.outputVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", label: "Mute", size: 12) {
                if player.outputVolume > 0 { beforeMute = player.outputVolume; player.outputVolume = 0 } else { player.outputVolume = max(beforeMute, 0.1) }
            }
            VolumeTrack()
        }
    }
}

struct VolumeTrack: View {
    @Environment(PlayerController.self) private var player
    @State private var hovering = false

    var body: some View {
        SlimTrack(fraction: player.outputVolume, thick: hovering) { player.outputVolume = $0 } onEnd: {}
            .onHover { hovering = $0 }
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(player.outputVolume * 100))%")
            .accessibilityAdjustableAction { player.outputVolume = min(max(player.outputVolume + ($0 == .increment ? 0.05 : -0.05), 0), 1) }
    }
}
