import SwiftUI
import UniformTypeIdentifiers

/// Music from outside YouTube Music: files on this iPhone, a WebDAV share,
/// JioSaavn and addon servers.
struct SourcesView: View {
    @Environment(PlayerController.self) private var player
    @State private var importing = false
    @State private var webdavURL = WebDAV.savedURL
    @State private var webdavUser = WebDAV.savedUsername
    @State private var webdavPassword = ""
    @State private var query = ""
    @State private var results: [Song] = []
    @State private var searching = false
    private var local: LocalLibrary { LocalLibrary.shared }

    var body: some View {
        List {
            #if os(macOS)
            WatchedFoldersSection()
            #endif
            Section {
                Button { importing = true } label: { Label("Import Audio Files…", systemImage: "square.and.arrow.down") }
                if !local.songs.isEmpty {
                    Button { player.play(local.songs, source: "On This \(DeviceName.short)") } label: {
                        Label("Play All (\(local.songs.count))", systemImage: "play.fill")
                    }
                }
                ForEach(local.songs) { song in
                    SongRow(song: song, onRemove: local.isLinked(song) ? nil : { local.remove(song) }) { player.play(local.songs, startAt: local.songs.firstIndex(of: song) ?? 0, source: "On This \(DeviceName.short)") }
                        .swipeActions {
                            if !local.isLinked(song) { Button("Delete", role: .destructive) { local.remove(song) } }
                        }
                }
            } header: {
                Text("On This \(DeviceName.short)")
            } footer: {
                Text("MP3, AAC/M4A, ALAC, FLAC, WAV and AIFF. \(DeviceName.filesHint)")
            }

            Section {
                TextField("https://cloud.example.com/remote.php/dav/files/me/Music", text: $webdavURL)
                    .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                TextField("Username", text: $webdavUser)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password (kept in the Keychain)", text: $webdavPassword)
                Button("Save") {
                    WebDAV.configure(url: webdavURL, username: webdavUser, password: webdavPassword)
                    webdavPassword = ""
                }
                .disabled(webdavURL.isEmpty)
                if !WebDAV.savedURL.isEmpty {
                    NavigationLink(value: Route.webdav(path: "", name: "WebDAV")) { Label("Browse", systemImage: "folder") }
                }
            } header: {
                Text("WebDAV")
            }

            Section {
                HStack {
                    TextField("Search JioSaavn", text: $query)
                        .onSubmit { search() }
                    if searching { ProgressView() }
                }
                ForEach(results) { song in
                    SongRow(song: song) { player.play(results, startAt: results.firstIndex(of: song) ?? 0, source: "Search") }
                }
            } header: {
                Text("Search Other Catalogues")
            }
        }
        .navigationTitle("Sources")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await local.importFiles(urls) } }
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searching = true
        Task {
            results = await JioSaavn.search(text)
            searching = false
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
            if let error { Text(error).foregroundStyle(.red) }
            if !songs.isEmpty {
                Button { player.play(songs, source: name) } label: { Label("Play Folder", systemImage: "play.fill") }
            }
            ForEach(entries) { entry in
                if entry.isFolder {
                    NavigationLink(value: Route.webdav(path: entry.path, name: entry.name)) {
                        Label(entry.name, systemImage: "folder")
                    }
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
                }
            }
        }
        .overlay { if loading { ProgressView() } }
        .navigationTitle(name)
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
