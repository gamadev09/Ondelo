import SwiftUI

/// The small player: its own window that stays on top, and the menu bar's popover.
struct MiniPlayer: View {
    var artSize: CGFloat = 248
    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library

    var body: some View {
        VStack(spacing: 12) {
            if let song = player.currentSong {
                ArtworkView(url: song.artwork(600), localFile: song.offlineArtwork, cornerRadius: 12)
                    .frame(width: artSize, height: artSize)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).type(.titleMedium)
                        Text(song.artist).type(.bodyMedium).foregroundStyle(.white.opacity(0.65))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    BarButton(icon: library.isLiked(song) ? "heart.fill" : "heart", label: "Like", active: library.isLiked(song)) {
                        library.toggleLike(song)
                    }
                    .padding(.trailing, -6)
                }
                PlayerScrubber()
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note").frame(width: artSize, height: artSize)
            }
            TransportRow(scale: 0.72).disabled(player.currentSong == nil)
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                VolumeTrack()
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        .frame(width: artSize + 32)
        .foregroundStyle(.white)
        .background { LiveArtworkBackdrop() }
        .environment(\.colorScheme, .dark)
    }
}

/// Keeps its window above the others.
struct FloatingWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            window?.level = .floating
            window?.collectionBehavior.insert(.fullScreenAuxiliary)
            window?.isMovableByWindowBackground = true
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

/// What the Mac app adds to Settings.
struct MacSettingsSection: View {
    @AppStorage("menuBarPlayer") private var menuBarPlayer = true

    var body: some View {
        Section("Mac") {
            Toggle("Show player in the menu bar", isOn: $menuBarPlayer)
            Picker("Sound output", selection: Binding(
                get: { OutputDevices.shared.followsSystem ? nil : OutputDevices.shared.pickedUID },
                set: { uid in OutputDevices.shared.pick(OutputDevices.shared.all.first { $0.uid == uid }) })) {
                Text("System Output").tag(String?.none)
                ForEach(OutputDevices.shared.all) { Text($0.name).tag(String?.some($0.uid)) }
            }
        }
    }
}
