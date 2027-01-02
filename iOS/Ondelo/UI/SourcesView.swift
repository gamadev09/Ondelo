import SwiftUI
import UniformTypeIdentifiers

/// Music stored on this iPhone (Android `LocalFolder` / Local Music).
struct SourcesView: View {
    @Environment(PlayerController.self) private var player
    @State private var importing = false
    private var local: LocalLibrary { LocalLibrary.shared }

    var body: some View {
        List {
            if !local.songs.isEmpty {
                HStack(spacing: 12) {
                    Button { player.play(local.songs, source: "Local Music") } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    Button { player.play(local.songs, source: "Local Music", shuffle: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                ForEach(local.songs) { song in
                    SongRow(song: song, onRemove: local.isLinked(song) ? nil : { local.remove(song) }) {
                        player.play(local.songs, startAt: local.songs.firstIndex(of: song) ?? 0, source: "Local Music")
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        if !local.isLinked(song) { Button("Delete", role: .destructive) { local.remove(song) } }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.sonoraBackground)
        .emptyState(local.songs.isEmpty) {
            ContentUnavailableView {
                Label("No local music", systemImage: "folder")
            } description: {
                Text("Import MP3, AAC/M4A, ALAC, FLAC, WAV or AIFF files.")
            } actions: {
                Button("Import Audio Files…") { importing = true }
                    .font(.inter(14, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.sonoraAccent, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .ondeloPageTitle("Local Music")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Import Audio Files")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await local.importFiles(urls) } }
        }
    }
}

struct WebDAVFolderView: View {
    let path: String
    let name: String
    @Environment(PlayerController.self) private var player
    @State private var entries: [WebDAV.Entry] = []
    @State private var error: String?
    @State private var loading = true

    private var songs: [Song] {
        entries.filter { !$0.isFolder }.map { WebDAV.song(for: $0, folderName: name) }
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).listRowBackground(Color.clear) }
            if !songs.isEmpty {
                Button { player.play(songs, source: name) } label: { Label("Play Folder", systemImage: "play.fill") }
                    .listRowBackground(Color.clear)
            }
            ForEach(entries) { entry in
                if entry.isFolder {
                    NavigationLink(value: Route.webdav(path: entry.path, name: entry.name)) {
                        Label(entry.name, systemImage: "folder")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Button {
                        let all = songs
                        player.play(all, startAt: all.firstIndex { $0.videoId == "dav:\(entry.path)" } ?? 0, source: name)
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: "music.note")
                            Spacer()
                            if let size = entry.size {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.sonoraBackground)
        .overlay { if loading { ProgressView() } }
        .ondeloPageTitle(name)
        .task {
            do {
                entries = try await WebDAV.shared.list(path)
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
