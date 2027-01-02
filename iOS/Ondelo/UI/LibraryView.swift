import SwiftUI

/// Library, laid out as Android's (`LibraryScreen.kt` + `LibraryPhoneParts.kt`):
/// black scroll view, floating glass History + Account controls, monochrome
/// device folder link rows, and horizontal 5-card shelves with "Show all" grids.
struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var newPlaylistName = ""
    @State private var showNewPlaylist = false
    @State private var showSpotifyImport = false
    @State private var showLogin = false
    @State private var remotePlaylists: [ShelfItem] = []
    @State private var albums: [ShelfItem] = []
    @State private var artists: [ShelfItem] = []
    @State private var subscriptions: [ShelfItem] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Top bar: on iPad, Library title sits on the same row as the Top Floating Pill + actions.
                HStack(spacing: 10) {
                    if horizontalSizeClass == .regular {
                        Text("Library")
                            .type(.displayLarge)
                    }
                    Spacer()
                    NavigationLink(value: Route.history) {
                        TopGlassButton {
                            Image(systemName: "clock")
                                .font(.system(size: 18, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("History")
                    AccountButton()
                }
                .frame(minHeight: horizontalSizeClass == .regular ? FloatingBars.topTabBarHeight : nil)
                .padding(.horizontal, pageGutter)
                .padding(.top, horizontalSizeClass == .regular ? 6 : 0)
                .padding(.bottom, 8)

                if horizontalSizeClass != .regular {
                    Text("Library")
                        .type(.displayLarge)
                        .padding(.horizontal, pageGutter)
                        .padding(.vertical, 8)
                }

                // Device folder links (matching Android libraryLinks).
                VStack(spacing: 0) {
                    NavigationLink(value: Route.downloads) {
                        libraryLinkRow("Downloads", icon: "arrow.down.circle")
                    }
                    .buttonStyle(.plain)
                    libraryDivider
                    NavigationLink(value: Route.sources) {
                        libraryLinkRow("Local Music", icon: "folder")
                    }
                    .buttonStyle(.plain)
                    libraryDivider
                    NavigationLink(value: Route.offlineVault) {
                        libraryLinkRow("Offline Vault", icon: "internaldrive")
                    }
                    .buttonStyle(.plain)
                    libraryDivider
                    Button { showSpotifyImport = true } label: {
                        libraryLinkRow("Import from Spotify", icon: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(.plain)
                    if !WebDAV.savedURL.isEmpty {
                        libraryDivider
                        NavigationLink(value: Route.webdav(path: "", name: "WebDAV")) {
                            libraryLinkRow("WebDAV", icon: "icloud")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 18)

                // On Device shelf (when saved items or downloads exist).
                if !library.saved.isEmpty || !downloads.downloaded.isEmpty {
                    onDeviceShelf
                }

                // Playlists shelf (local + YouTube Music, capped at 5 + New playlist card).
                playlistsShelf

                if auth.isSignedIn {
                    if !albums.isEmpty {
                        libraryShelf(title: "Albums", items: albums, showAll: .accountLibrary(.albums))
                    }
                    if !artists.isEmpty {
                        libraryShelf(title: "Artists", items: artists, showAll: .accountLibrary(.artists))
                    }
                    if !subscriptions.isEmpty {
                        libraryShelf(title: "Subscriptions", items: subscriptions, showAll: .accountLibrary(.subscriptions))
                    }
                } else {
                    signInPrompt
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Color.sonoraBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: auth.isSignedIn) { await loadAccountShelves() }
        .refreshable { await loadAccountShelves() }
        .sheet(isPresented: $showLogin) { LoginView() }
        .sheet(isPresented: $showSpotifyImport) {
            SpotifyImportSheet { Task { await loadAccountShelves() } }
        }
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

    private func libraryLinkRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
            Text(title)
                .type(.bodyLarge)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sonoraSecondary)
        }
        .padding(.horizontal, pageGutter)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }

    private var libraryDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, pageGutter + 40)
    }

    private var onDeviceShelf: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "On Device")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    if !downloads.downloaded.isEmpty {
                        NavigationLink(value: Route.downloads) {
                            librarySquareCard(
                                title: "Downloads",
                                subtitle: "\(downloads.downloaded.count) songs",
                                url: downloads.downloaded.first?.artwork(360)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if !library.liked.isEmpty {
                        NavigationLink(value: Route.liked) {
                            librarySquareCard(
                                title: "Liked Songs",
                                subtitle: "\(library.liked.count) songs",
                                url: library.liked.first?.artwork(360)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(library.saved.prefix(3)) { page in
                        NavigationLink(value: Route.browse(page.item)) {
                            librarySquareCard(
                                title: page.title,
                                subtitle: page.subtitle,
                                url: Artwork.url(page.thumbnailUrl, size: 360),
                                circle: page.kind == "artist"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, pageGutter)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 24)
    }

    private var playlistsShelf: some View {
        let localCards = Array(library.playlists.prefix(5))
        let remaining = max(0, 5 - localCards.count)
        let ytCards = Array(remotePlaylists.prefix(remaining))

        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(
                title: "Playlists",
                showAll: auth.isSignedIn ? .accountLibrary(.playlists) : nil
            )
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    if localCards.isEmpty && ytCards.isEmpty {
                        newPlaylistCard
                    }
                    ForEach(localCards) { playlist in
                        NavigationLink(value: Route.localPlaylist(playlist.id)) {
                            librarySquareCard(
                                title: playlist.name,
                                subtitle: "\(playlist.songs.count) songs",
                                url: playlist.songs.first?.artwork(360)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(ytCards) { item in
                        ShelfCard(item: item, size: 150)
                    }
                    if !(localCards.isEmpty && ytCards.isEmpty) {
                        newPlaylistCard
                    }
                }
                .padding(.horizontal, pageGutter)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 24)
    }

    private var newPlaylistCard: some View {
        Button { showNewPlaylist = true } label: {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.sonoraSurfaceVariant)
                    .frame(width: 150, height: 150)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08))
                    }
                Text("New playlist")
                    .type(.titleMedium)
                    .lineLimit(1)
                    .padding(.top, 10)
            }
            .frame(width: 150)
        }
        .buttonStyle(.plain)
    }

    private func libraryShelf(title: String, items: [ShelfItem], showAll: Route) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title, showAll: items.count > 5 ? showAll : nil)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items.prefix(5)) { item in
                        ShelfCard(item: item, size: 150)
                    }
                }
                .padding(.horizontal, pageGutter)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 24)
    }

    private func librarySquareCard(title: String, subtitle: String, url: URL?, circle: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(url: url, cornerRadius: circle ? 75 : 12, circle: circle)
                .frame(width: 150, height: 150)
                .overlay {
                    if !circle {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08))
                    }
                }
            Text(title).type(.titleMedium).lineLimit(1).padding(.top, 10)
            Text(subtitle).type(.bodyMedium).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
        }
        .frame(width: 150)
        .contentShape(Rectangle())
    }

    private var signInPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in to YouTube Music")
                .type(.titleMedium)
            Text("Sync your playlists, albums, artists and subscriptions across devices.")
                .type(.bodyMedium)
                .foregroundStyle(Color.sonoraSecondary)
            Button { showLogin = true } label: {
                Text("Sign in")
                    .font(.inter(14, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Color.sonoraAccent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, pageGutter)
        .padding(.top, 8)
    }

    private func loadAccountShelves() async {
        guard auth.isSignedIn else {
            remotePlaylists = []
            albums = []
            artists = []
            subscriptions = []
            return
        }
        async let p = MusicRepository.libraryPlaylists()
        async let a = MusicRepository.libraryAlbums()
        async let r = MusicRepository.libraryArtists()
        async let s = MusicRepository.librarySubscriptions()
        remotePlaylists = (try? await p) ?? []
        albums = (try? await a) ?? []
        artists = (try? await r) ?? []
        subscriptions = (try? await s) ?? []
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
                .listRowBackground(Color.clear)

                ForEach(Array(songs.enumerated()), id: \.element.videoId) { index, song in
                    SongRow(song: song, onRemove: onDelete.map { delete in { delete(IndexSet(integer: index)) } }) {
                        player.play(songs, startAt: index, source: title)
                    }
                    .listRowBackground(Color.clear)
                }
                .onDelete(perform: onDelete)
                .onMove(perform: onMove)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.sonoraBackground)
        .emptyState(songs.isEmpty) { ContentUnavailableView(emptyText, systemImage: "music.note") }
        .ondeloPageTitle(title)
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
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            if let song { Button("Cancel", role: .destructive) { downloads.cancel(song) } }
                        }
                    }
                }
            }
            Section {
                ForEach(Array(downloads.downloaded.enumerated()), id: \.element.videoId) { index, song in
                    SongRow(song: song) { player.play(downloads.downloaded, startAt: index, source: "Downloads") }
                        .listRowBackground(Color.clear)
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
        .scrollContentBackground(.hidden)
        .background(Color.sonoraBackground)
        .emptyState(downloads.downloaded.isEmpty && downloads.active.isEmpty) {
            ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                   description: Text("Download songs to listen offline."))
        }
        .ondeloPageTitle("Downloads")
    }
}

struct OfflineVaultView: View {
    @Environment(PlayerController.self) private var player
    @State private var songs: [Song] = []

    var body: some View {
        SongListPage(
            title: "Offline Vault",
            songs: songs,
            emptyText: "No songs in Offline Vault yet. Songs you play will be saved here automatically.",
            onDelete: { offsets in
                for index in offsets {
                    player.removeFromOfflineVault(songs[index])
                }
                songs = player.cachedSongs()
            }
        )
        .onAppear { songs = player.cachedSongs() }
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
            // Replay card matching Android HistoryScreen.kt.
            NavigationLink(value: Route.replay) {
                HStack(spacing: 14) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replay").type(.titleMedium).foregroundStyle(.primary)
                        Text("Your top songs, artists and habits").type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.sonoraSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if auth.isSignedIn {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if source == .device || !auth.isSignedIn {
                deviceHistory
            } else {
                accountHistory
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.sonoraBackground)
        .emptyState(nothingPlayed) {
            ContentUnavailableView(source == .account && auth.isSignedIn ? "No history on your account" : "No history yet", systemImage: "clock")
        }
        .ondeloPageTitle("History")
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
                        .listRowBackground(Color.clear)
                        .swipeActions { Button("Remove", role: .destructive) { library.removeHistory(entry) } }
                }
            }
        }
    }

    @ViewBuilder
    private var accountHistory: some View {
        switch remote {
        case .loading:
            OndeloLoadingMark(size: 24).frame(maxWidth: .infinity).listRowBackground(Color.clear)
        case .failed(let message):
            ErrorStateView(message: message) { Task { await loadRemote() } }.listRowBackground(Color.clear)
        case .loaded(let sections):
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(Array(section.songs.enumerated()), id: \.offset) { _, song in
                        SongRow(song: song, onRemove: song.feedbackToken.map { token in { Task { await removeRemote(song, token: token) } } }) {
                            player.startRadio(song)
                        }
                        .listRowBackground(Color.clear)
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
            case .loading: OndeloLoadingState().frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .background(Color.sonoraBackground)
        .ondeloPageTitle("Your Mixes")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { state = .loaded(try await MusicRepository.mixes()) }
        catch { state = .failed(error.localizedDescription) }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case `default` = "Default"
    case titleAsc = "Title (A–Z)"
    case titleDesc = "Title (Z–A)"
    var id: String { rawValue }
}

struct AccountLibraryView: View {
    var kind: AccountLibraryKind
    @State private var state: LoadState<[ShelfItem]> = .loading
    @State private var sort: LibrarySort = .default

    private func sorted(_ items: [ShelfItem]) -> [ShelfItem] {
        switch sort {
        case .default: return items
        case .titleAsc: return items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .titleDesc: return items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedDescending }
        }
    }

    var body: some View {
        Group {
            switch state {
            case .loading: OndeloLoadingState().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let items):
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 20) {
                        ForEach(sorted(items)) { ShelfCard(item: $0, size: nil) }
                    }
                    .padding(pageGutter)
                }
            }
        }
        .background(Color.sonoraBackground)
        .ondeloPageTitle(kind.rawValue)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort")
            }
        }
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
