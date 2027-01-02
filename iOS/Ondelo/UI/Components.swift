import SwiftUI

/// Every page a NavigationStack can push.
enum Route: Hashable {
    case browse(BrowseItem)
    case shelves(title: String, browseId: String, params: String?)
    case localPlaylist(UUID)
    case liked
    case downloads
    case offlineVault
    case history
    case settings
    case accountLibrary(AccountLibraryKind)
    case mixes
    case equalizer
    case sources
    case webdav(path: String, name: String)
    case replay
}

enum AccountLibraryKind: String, Hashable, CaseIterable, Identifiable {
    case playlists = "Playlists", albums = "Albums", artists = "Artists", subscriptions = "Subscriptions"
    var id: String { rawValue }
}

extension View {
    /// Wires every [Route] to its screen; applied once per tab's stack.
    func sonoraDestinations() -> some View {
        navigationDestination(for: Route.self) { RouteView(route: $0) }
    }

    /// Room under content for the floating bars is left by the tab's stack
    /// (see `RootView.tabStack`); kept so older call sites still compile.
    func miniPlayerInset() -> some View { self }
}

/// The screen a [Route] leads to.
struct RouteView: View {
    var route: Route

    var body: some View {
        switch route {
        case .browse(let item):
            switch item.type {
            case .artist: ArtistView(browseId: item.browseId, title: item.title)
            default: CollectionView(item: item)
            }
        case .shelves(let title, let browseId, let params):
            ShelvesView(title: title, browseId: browseId, params: params)
        case .localPlaylist(let id): LocalPlaylistView(id: id)
        case .liked: LikedSongsView()
        case .downloads: DownloadsView()
        case .offlineVault: OfflineVaultView()
        case .history: HistoryView()
        case .settings: SettingsView()
        case .accountLibrary(let kind): AccountLibraryView(kind: kind)
        case .equalizer: EqualizerView()
        case .sources: SourcesView()
        case .webdav(let path, let name): WebDAVFolderView(path: path, name: name)
        case .replay: ReplayView()
        case .mixes: MixesView()
        }
    }
}

extension Song {
    @MainActor var offlineArtwork: URL? { DownloadManager.shared.artworkFile(for: self) ?? LocalLibrary.shared.artworkURL(for: self) }
}

/// One track in a list.
struct SongRow: View {
    var song: Song
    var index: Int? = nil
    var showArtwork = true
    /// Adds "Remove" to the row's menus, for lists a swipe would remove it from.
    var onRemove: (() -> Void)? = nil
    var action: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let index, !showArtwork {
                    Text("\(index)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        #if os(macOS)
                        .frame(width: 26, alignment: .leading)
                        #else
                        .frame(width: 26)
                        #endif
                }
                if showArtwork {
                    ArtworkView(url: song.artwork(120), localFile: song.offlineArtwork)
                        .frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if player.currentSong?.videoId == song.videoId {
                            Image(systemName: "waveform").font(.caption.weight(.bold))
                                .foregroundStyle(Color.primary)
                                .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                                .accessibilityLabel("Now playing")
                        }
                        Text(song.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 4) {
                        if downloads.isDownloaded(song) {
                            Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Color.sonoraAccent)
                        }
                        if song.isVideo { Image(systemName: "play.rectangle").font(.caption2) }
                        Text([song.artist, song.durationText, song.sourceQuality].compactMap { $0 }.joined(separator: " • "))
                            .lineLimit(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .rowHover()
        }
        .buttonStyle(.plain)
        .contextMenu { menuItems }
    }

    @ViewBuilder private var menuItems: some View {
        SongMenuItems(song: song)
        if let onRemove {
            Divider()
            Button(role: .destructive, action: onRemove) { Label("Remove From List", systemImage: "minus.circle") }
        }
    }
}

/// The long-press / "…" actions for a song (Android `SongActionsMenu`).
struct SongMenu<Label: View>: View {
    var song: Song
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu { SongMenuItems(song: song) } label: { label() }.customLabelMenu()
    }
}

struct SongMenuItems: View {
    var song: Song
    @Environment(PlayerController.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        Button { player.playNext([song]) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { player.addToQueue([song]) } label: { Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
        Button { player.startRadio(song) } label: { Label("Start Radio", systemImage: "dot.radiowaves.left.and.right") }
        Divider()
        Button { library.toggleLike(song) } label: {
            library.isLiked(song)
                ? Label("Remove from Liked", systemImage: "heart.slash")
                : Label("Like", systemImage: "heart")
        }
        Button { navigation.playlistPickerSongs = [song] } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        if downloads.isDownloaded(song) {
            Button(role: .destructive) { downloads.delete(song) } label: { Label("Remove Download", systemImage: "trash") }
        } else if downloads.state(of: song) == nil {
            Button { downloads.download([song]) } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
        Divider()
        if let artistId = song.artistId {
            Button {
                navigation.open(.browse(BrowseItem(browseId: artistId, title: song.artist, subtitle: "", type: .artist)))
            } label: { Label("Go to Artist", systemImage: "music.mic") }
        } else if !song.artist.isEmpty {
            Button {
                Task {
                    if let page = try? await MusicRepository.search(song.artist, filter: .artists),
                       let first = page.results.lazy.compactMap({ result -> BrowseItem? in
                           if case .browse(let item) = result { return item }
                           return nil
                       }).first {
                        navigation.open(.browse(BrowseItem(browseId: first.browseId, title: first.title, subtitle: first.subtitle,
                                                           thumbnailUrl: first.thumbnailUrl, type: .artist)))
                    }
                }
            } label: { Label("Go to Artist", systemImage: "music.mic") }
        }
        if let albumId = song.albumId {
            Button {
                navigation.open(.browse(BrowseItem(browseId: albumId, title: song.albumName ?? "Album", subtitle: "", type: .album)))
            } label: { Label("Go to Album", systemImage: "square.stack") }
        } else if let albumName = song.albumName, !albumName.isEmpty {
            Button {
                Task {
                    if let page = try? await MusicRepository.search("\(song.artist) \(albumName)", filter: .albums),
                       let first = page.results.lazy.compactMap({ result -> BrowseItem? in
                           if case .browse(let item) = result { return item }
                           return nil
                       }).first {
                        navigation.open(.browse(BrowseItem(browseId: first.browseId, title: first.title, subtitle: first.subtitle,
                                                           thumbnailUrl: first.thumbnailUrl, type: .album)))
                    }
                }
            } label: { Label("Go to Album", systemImage: "square.stack") }
        }
        Button { navigation.songInfo = song } label: { Label("Song Info", systemImage: "info.circle") }
        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")!) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }
}

/// A shelf on any page (artist pages, moods): the feed's own layouts.
struct ShelfView: View {
    var shelf: HomeShelf
    var body: some View { FeedShelf(shelf: shelf) }
}

/// A cover and two lines under it (Android `ShelfCard` / `VideoShelfCard`):
/// opens the album, playlist or artist, or plays a song as a radio.
struct ShelfCard: View {
    var item: ShelfItem
    /// The card's width; nil fills a grid cell.
    var size: CGFloat? = 150
    var onPlay: (() -> Void)? = nil

    var body: some View {
        if let browse = item.asBrowse {
            NavigationLink(value: Route.browse(browse)) { content }
                .buttonStyle(.plain)
        } else {
            Button {
                if let onPlay { onPlay() } else if let song = item.asSong { PlayerController.shared.startRadio(song) }
            } label: { content }
                .buttonStyle(.plain)
                .contextMenu { if let song = item.asSong { SongMenuItems(song: song) } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(item.isVideo ? 16 / 9 : 1, contentMode: .fit)
                .overlay {
                    ArtworkView(url: item.isVideo ? Artwork.url(item.thumbnailUrl, size: 480).map { $0 }
                                    : Artwork.url(item.thumbnailUrl, size: 360), cornerRadius: 12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
            Text(item.title).type(.titleMedium).lineLimit(1).padding(.top, 10)
            Text(item.subtitle).type(.bodyMedium).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
        }
        .frame(width: size)
        .contentShape(Rectangle())
    }
}

/// A browse result row (album / artist / playlist) in search.
struct BrowseRow: View {
    var item: BrowseItem

    var body: some View {
        NavigationLink(value: Route.browse(item)) {
            HStack(spacing: 12) {
                ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 120), circle: item.type == .artist)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(1)
                    Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .rowHover()
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// A message in the middle of a list that has nothing in it. As a row it sits in the corner on a Mac.
    func emptyState<Message: View>(_ shown: Bool, @ViewBuilder message: () -> Message) -> some View {
        overlay { if shown { message().allowsHitTesting(false) } }
    }
}

struct ErrorStateView: View {
    var message: String
    var retry: () -> Void
    @State private var loggingIn = false

    private var needsAccount: Bool { message == InnerTubeError.needsAccount }

    var body: some View {
        ContentUnavailableView {
            Label(needsAccount ? "Log In to Your Account" : "Couldn't load",
                  systemImage: needsAccount ? "person.crop.circle" : "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button { if needsAccount { loggingIn = true } else { retry() } } label: {
                // Its own capsule: the Mac greys a prominent button out in a window that isn't in front.
                Text(needsAccount ? "Log In" : "Try Again")
                    .font(.inter(14, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Color.sonoraAccent, in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $loggingIn, onDismiss: retry) {
            LoginView()
                #if os(macOS)
                .frame(width: 520, height: 680)
                #endif
        }
    }
}

/// Simple async-load state shared by the catalogue screens.
enum LoadState<Value> {
    case loading
    case loaded(Value)
    case failed(String)
}

/// Sign-in prompt card matching Android's `SignInBanner`.
struct SignInBanner: View {
    var onSignIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in to YouTube Music")
                .type(.titleMedium)
            Text("Get personalized recommendations, mixes and your library.")
                .type(.bodyMedium)
                .foregroundStyle(Color.sonoraSecondary)
            Button(action: onSignIn) {
                Text("Sign in")
                    .font(.inter(14, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Color.sonoraAccent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
