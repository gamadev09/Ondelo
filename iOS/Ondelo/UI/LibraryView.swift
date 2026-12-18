import SwiftUI

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(AuthStore.self) private var auth
    @State private var newPlaylistName = ""
    @State private var showNewPlaylist = false

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.liked) {
                    row("Liked Songs", icon: "heart.fill", count: library.liked.count)
                }
                NavigationLink(value: Route.downloads) {
                    row("Downloads", icon: "arrow.down.circle.fill", count: downloads.downloaded.count)
                }
                NavigationLink(value: Route.history) {
                    row("History", icon: "clock.fill", count: nil)
                }
                NavigationLink(value: Route.replay) {
                    row("Replay", icon: "chart.bar.fill", count: nil)
                }
                NavigationLink(value: Route.sources) {
                    row("On This \(DeviceName.short) & Sources", icon: "externaldrive.fill", count: LocalLibrary.shared.songs.isEmpty ? nil : LocalLibrary.shared.songs.count)
                }
            }

            if auth.isSignedIn {
                Section("YouTube Music") {
                    NavigationLink(value: Route.mixes) {
                        row("Your Mixes", icon: "sparkles", count: nil)
                    }
                    NavigationLink(value: Route.browse(BrowseItem(browseId: "VLLM", title: "Your Likes", subtitle: "",
                                                                  type: .playlist))) {
                        row("Your Likes", icon: "hand.thumbsup.fill", count: nil)
                    }
                    NavigationLink(value: Route.browse(BrowseItem(browseId: "FEmusic_liked_videos", title: "Songs",
                                                                  subtitle: "", type: .playlist))) {
                        row("Songs", icon: "music.note", count: nil)
                    }
                    ForEach(AccountLibraryKind.allCases) { kind in
                        NavigationLink(value: Route.accountLibrary(kind)) {
                            row(kind.rawValue, icon: icon(for: kind), count: nil)
                        }
                    }
                }
            }

            if !library.saved.isEmpty {
                Section("Saved") {
                    ForEach(library.saved) { page in
                        NavigationLink(value: Route.browse(page.item)) {
                            HStack(spacing: 12) {
                                ArtworkView(url: Artwork.url(page.thumbnailUrl, size: 120), circle: page.kind == "artist")
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading) {
                                    Text(page.title).lineLimit(1)
                                    Text(page.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in offsets.map { library.saved[$0] }.forEach { library.toggleSaved($0) } }
                }
            }

            Section {
                Button { showNewPlaylist = true } label: {
                    Label("New Playlist", systemImage: "plus")
                }
                ForEach(library.playlists) { playlist in
                    NavigationLink(value: Route.localPlaylist(playlist.id)) {
                        HStack(spacing: 12) {
                            ArtworkView(url: playlist.songs.first?.artwork(120))
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading) {
                                Text(playlist.name)
                                Text("\(playlist.songs.count) songs").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    offsets.map { library.playlists[$0].id }.forEach(library.deletePlaylist)
                }
            } header: {
                Text("Playlists")
            }
        }
        .navigationTitle("Library")
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
        #endif
        .alert("New Playlist", isPresented: $showNewPlaylist) {
            TextField("Name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
            Button("Create") {
                let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { library.createPlaylist(name) }
                newPlaylistName = ""
            }
        }
    }

    private func row(_ title: String, icon: String, count: Int?) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(Color.sonoraAccent)
                .frame(width: 28)
            Text(title)
            Spacer()
            if let count { Text("\(count)").foregroundStyle(.secondary) }
        }
    }

    private func icon(for kind: AccountLibraryKind) -> String {
        switch kind {
        case .playlists: return "music.note.list"
        case .albums: return "square.stack.fill"
        case .artists: return "music.mic"
        case .subscriptions: return "person.2.fill"
        }
    }
}

/// A list of songs with play / shuffle and per-row actions.
struct SongListPage: View {
    var title: String
    var songs: [Song]
    var emptyText: String
    var onDelete: ((IndexSet) -> Void)? = nil
    var onMove: ((IndexSet, Int) -> Void)? = nil
    @Environment(PlayerController.self) private var player

    var body: some View {
        List {
            if !songs.isEmpty {
                HStack(spacing: 12) {
                    Button { player.play(songs, source: title) } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    Button { player.play(songs, source: title, shuffle: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .listRowSeparator(.hidden)

                ForEach(Array(songs.enumerated()), id: \.element.videoId) { index, song in
                    SongRow(song: song, onRemove: onDelete.map { delete in { delete(IndexSet(integer: index)) } }) {
                        player.play(songs, startAt: index, source: title)
                    }
                }
                .onDelete(perform: onDelete)
                .onMove(perform: onMove)
            }
        }
        .listStyle(.plain)
        .emptyState(songs.isEmpty) { ContentUnavailableView(emptyText, systemImage: "music.note") }
        .navigationTitle(title)
    }
}

struct LikedSongsView: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        SongListPage(title: "Liked Songs", songs: library.liked, emptyText: "Songs you like appear here") { offsets in
            offsets.map { library.liked[$0] }.forEach(library.toggleLike)
        }
    }
}

struct LocalPlaylistView: View {
    var id: UUID
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        let playlist = library.playlist(id)
        SongListPage(title: playlist?.name ?? "Playlist", songs: playlist?.songs ?? [],
                     emptyText: "Add songs from any “…” menu",
                     onDelete: { library.remove(at: $0, from: id) },
                     onMove: { library.move(from: $0, to: $1, in: id) })
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { name = playlist?.name ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button { downloads.download(playlist?.songs ?? []) } label: { Label("Download All", systemImage: "arrow.down.circle") }
                        EditButton()
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { library.renamePlaylist(id, to: name) }
            }
    }
}

struct DownloadsView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerController.self) private var player

    var body: some View {
        List {
            let activeIds = downloads.active.keys.sorted()
            if !activeIds.isEmpty {
                Section("In progress") {
                    ForEach(activeIds, id: \.self) { id in
                        let song = downloads.activeSongs[id]
                        HStack(spacing: 12) {
                            ArtworkView(url: song?.artwork(120)).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song?.title ?? id).lineLimit(1)
                                switch downloads.active[id] {
                                case .downloading(let p)?: ProgressView(value: p)
                                case .failed(let message)?:
                                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                                default: Text("Waiting…").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if case .failed? = downloads.active[id] {
                                Button { downloads.retry(id) } label: { Image(systemName: "arrow.clockwise") }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .swipeActions {
                            if let song { Button("Cancel", role: .destructive) { downloads.cancel(song) } }
                        }
                    }
                }
            }
            Section {
                ForEach(Array(downloads.downloaded.enumerated()), id: \.element.videoId) { index, song in
                    SongRow(song: song) { player.play(downloads.downloaded, startAt: index, source: "Downloads") }
                }
                .onDelete { offsets in offsets.map { downloads.downloaded[$0] }.forEach(downloads.delete) }
            } header: {
                if !downloads.downloaded.isEmpty {
                    HStack {
                        Text("\(downloads.downloaded.count) songs • \(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))")
                        Spacer()
                        Button("Shuffle") { player.play(downloads.downloaded, source: "Downloads", shuffle: true) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .emptyState(downloads.downloaded.isEmpty && downloads.active.isEmpty) {
            ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                   description: Text("Download songs to listen offline."))
        }
        .navigationTitle("Downloads")
    }
}

struct HistoryView: View {
    enum Source: String, CaseIterable, Identifiable {
        case device, account
        var id: String { rawValue }
        var label: String { self == .device ? "This \(DeviceName.short)" : "YouTube Music" }
    }

    @Environment(LibraryStore.self) private var library
    @Environment(PlayerController.self) private var player
    @Environment(AuthStore.self) private var auth
    @State private var confirmClear = false
    @State private var source: Source = .device
    @State private var remote: LoadState<[RemoteHistorySection]> = .loading

    var body: some View {
        List {
            if auth.isSignedIn {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }
            if source == .device || !auth.isSignedIn {
                deviceHistory
            } else {
                accountHistory
            }
        }
        .listStyle(.plain)
        .emptyState(nothingPlayed) {
            ContentUnavailableView(source == .account && auth.isSignedIn ? "No history on your account" : "No history yet", systemImage: "clock")
        }
        .navigationTitle("History")
        .toolbar {
            if source == .device && !library.history.isEmpty {
                Button("Clear") { confirmClear = true }
            }
        }
        .confirmationDialog("Clear all listening history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { library.clearHistory() }
        }
        .task(id: source) { if source == .account { await loadRemote() } }
        .refreshable { if source == .account { await loadRemote() } }
    }

    private var nothingPlayed: Bool {
        guard source == .account, auth.isSignedIn else { return library.history.isEmpty }
        if case .loaded(let sections) = remote { return sections.isEmpty }
        return false
    }

    @ViewBuilder
    private var deviceHistory: some View {
        let grouped = Dictionary(grouping: library.history) { Calendar.current.startOfDay(for: $0.playedAt) }
        let days = grouped.keys.sorted(by: >)
        ForEach(days, id: \.self) { day in
            Section(day.formatted(.relative(presentation: .named, unitsStyle: .wide)).capitalized) {
                ForEach(grouped[day] ?? []) { entry in
                    SongRow(song: entry.song, onRemove: { library.removeHistory(entry) }) { player.startRadio(entry.song) }
                        .swipeActions { Button("Remove", role: .destructive) { library.removeHistory(entry) } }
                }
            }
        }
    }

    @ViewBuilder
    private var accountHistory: some View {
        switch remote {
        case .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .failed(let message):
            ErrorStateView(message: message) { Task { await loadRemote() } }
        case .loaded(let sections):
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(Array(section.songs.enumerated()), id: \.offset) { _, song in
                        SongRow(song: song, onRemove: song.feedbackToken.map { token in { Task { await removeRemote(song, token: token) } } }) {
                            player.startRadio(song)
                        }
                            .swipeActions {
                                if let token = song.feedbackToken {
                                    Button("Remove", role: .destructive) { Task { await removeRemote(song, token: token) } }
                                }
                            }
                    }
                }
            }
        }
    }

    private func loadRemote() async {
        do { remote = .loaded(try await MusicRepository.history()) }
        catch { remote = .failed(error.localizedDescription) }
    }

    private func removeRemote(_ song: Song, token: String) async {
        guard case .loaded(var sections) = remote else { return }
        for i in sections.indices { sections[i].songs.removeAll { $0.feedbackToken == token } }
        remote = .loaded(sections.filter { !$0.songs.isEmpty })
        try? await InnerTube.shared.sendFeedback(token)
    }
}

/// "Your mixes" — the account's personal mixes (My Supermix, Discover…).
struct MixesView: View {
    @State private var state: LoadState<[ShelfItem]> = .loading

    var body: some View {
        Group {
            switch state {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let items):
                if items.isEmpty {
                    ContentUnavailableView("No mixes yet", systemImage: "sparkles",
                                           description: Text("Listen a little more and YouTube Music will make some."))
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
                            ForEach(items) { item in
                                ShelfCard(item: item, size: nil) {
                                    if let song = item.asSong { PlayerController.shared.startRadio(song) }
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
        }
        .navigationTitle("Your Mixes")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { state = .loaded(try await MusicRepository.mixes()) }
        catch { state = .failed(error.localizedDescription) }
    }
}

struct AccountLibraryView: View {
    var kind: AccountLibraryKind
    @State private var state: LoadState<[ShelfItem]> = .loading

    var body: some View {
        Group {
            switch state {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let items):
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
                        ForEach(items) { ShelfCard(item: $0, size: nil) }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(kind.rawValue)
        .task { await load() }
    }

    private func load() async {
        do {
            switch kind {
            case .playlists: state = .loaded(try await MusicRepository.libraryPlaylists())
            case .albums: state = .loaded(try await MusicRepository.libraryAlbums())
            case .artists: state = .loaded(try await MusicRepository.libraryArtists())
            case .subscriptions: state = .loaded(try await MusicRepository.librarySubscriptions())
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// "Add to Playlist…" — a playlist on this device or on the YouTube Music account.
struct PlaylistPickerSheet: View {
    var songs: [Song]
    @Environment(LibraryStore.self) private var library
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var createOnAccount = false
    @State private var remote: LoadState<[ShelfItem]> = .loading
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New playlist", text: $newName)
                        Button("Create") { Task { await create() } }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || working)
                    }
                    if auth.isSignedIn {
                        Toggle("Create on YouTube Music", isOn: $createOnAccount)
                    }
                }
                Section("On this \(DeviceName.short)") {
                    if library.playlists.isEmpty {
                        Text("No playlists yet").foregroundStyle(.secondary)
                    }
                    ForEach(library.playlists) { playlist in
                        Button {
                            library.add(songs, to: playlist.id)
                            dismiss()
                        } label: {
                            row(playlist.name, count: "\(playlist.songs.count)", art: playlist.songs.first?.artwork(120))
                        }
                    }
                }
                if auth.isSignedIn {
                    Section("YouTube Music") {
                        switch remote {
                        case .loading: ProgressView()
                        case .failed(let message): Text(message).foregroundStyle(.secondary)
                        case .loaded(let items):
                            if items.isEmpty { Text("No playlists on your account").foregroundStyle(.secondary) }
                            ForEach(items) { item in
                                Button { Task { await addRemote(item) } } label: {
                                    row(item.title, count: nil, art: Artwork.url(item.thumbnailUrl, size: 120))
                                }
                                .disabled(working)
                            }
                        }
                    }
                }
            }
            .navigationTitle(songs.count == 1 ? "Add “\(songs[0].title)”" : "Add \(songs.count) songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if working { ToolbarItem(placement: .confirmationAction) { ProgressView() } }
            }
            .task { await loadRemote() }
            .alert("Couldn't add", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, count: String?, art: URL?) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: art).frame(width: 40, height: 40)
            Text(title).foregroundStyle(.primary).lineLimit(1)
            Spacer()
            if let count { Text(count).foregroundStyle(.secondary) }
        }
    }

    private func loadRemote() async {
        guard auth.isSignedIn else { return }
        do { remote = .loaded(try await MusicRepository.editablePlaylists()) }
        catch { remote = .failed(error.localizedDescription) }
    }

    private func create() async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if createOnAccount {
            working = true
            defer { working = false }
            do {
                _ = try await InnerTube.shared.createPlaylist(title: name, videoIds: songs.map(\.videoId))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        } else {
            library.createPlaylist(name, songs: songs)
            dismiss()
        }
    }

    private func addRemote(_ item: ShelfItem) async {
        guard let id = item.browseId else { return }
        working = true
        defer { working = false }
        do {
            try await InnerTube.shared.addToPlaylist(id, videoIds: songs.map(\.videoId))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
