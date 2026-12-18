import SwiftUI

/// Everything known about a track — Android's `SongInfoDialog`, plus the live
/// stream details ("stats for nerds") when it's the one playing.
struct SongInfoSheet: View {
    var song: Song
    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var link: String { "https://music.youtube.com/watch?v=\(song.videoId)" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        ArtworkView(url: song.artwork(240), localFile: song.offlineArtwork, cornerRadius: 8)
                            .frame(width: 72, height: 72)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title).font(.headline)
                            Text(song.artist).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Track") {
                    if let album = song.albumName { LabeledContent("Album", value: album) }
                    if let duration = song.durationText { LabeledContent("Duration", value: duration) }
                    LabeledContent("Type", value: song.isVideo ? "Music video" : "Song")
                    LabeledContent("Video ID") {
                        Text(song.videoId).font(.body.monospaced()).textSelection(.enabled)
                    }
                    LabeledContent("Liked", value: library.isLiked(song) ? "Yes" : "No")
                }
                if let file = downloads.fileURL(for: song) {
                    Section("Download") {
                        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        LabeledContent("Format", value: "AAC in M4A")
                    }
                }
                if player.currentSong?.videoId == song.videoId, let format = player.audioFormat {
                    Section("Now playing") {
                        LabeledContent("Quality", value: format.badge ?? "Standard")
                        LabeledContent("Format", value: format.detail)
                    }
                }
                if player.currentSong?.videoId == song.videoId, let stream = player.stream {
                    Section("Now streaming") {
                        LabeledContent("Client", value: stream.client)
                        if let mime = stream.mimeType { LabeledContent("Format", value: mime) }
                        if let bitrate = stream.bitrate { LabeledContent("Bitrate", value: "\(bitrate / 1000) kbps") }
                        if let loudness = stream.loudnessDb {
                            LabeledContent("Loudness", value: String(format: "%+.1f dB", loudness))
                        }
                        LabeledContent("URL expires", value: stream.expiresAt.formatted(date: .omitted, time: .shortened))
                    }
                }
                Section {
                    Button {
                        UIPasteboard.general.string = link
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "link")
                    }
                    ShareLink(item: URL(string: link)!) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
            .navigationTitle("Song Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
