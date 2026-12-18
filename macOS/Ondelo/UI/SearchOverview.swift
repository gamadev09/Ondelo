import SwiftUI

/// An unfiltered search: what was asked for, then a few of each kind. `top` is the artist or album
/// whose name was typed, and `topSongs` its songs. Without one, the matching `songs` lead.
struct SearchFindings {
    var top: BrowseItem?
    var topSongs: [Song] = []
    var artists: [BrowseItem] = []
    var albums: [BrowseItem] = []
    var songs: [Song] = []
    var playlists: [BrowseItem] = []
    var videos: [Song] = []

    var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty && playlists.isEmpty && videos.isEmpty }

    /// Asks for every kind at once. One kind failing only leaves its section out.
    static func load(_ text: String) async throws -> SearchFindings {
        async let artists = try? MusicRepository.search(text, filter: .artists)
        async let albums = try? MusicRepository.search(text, filter: .albums)
        async let songs = MusicRepository.search(text, filter: .songs)
        async let playlists = try? MusicRepository.search(text, filter: .playlists)
        async let videos = try? MusicRepository.search(text, filter: .videos)

        var found = SearchFindings(artists: items(await artists), albums: items(await albums),
                                   playlists: items(await playlists), videos: tracks(await videos))
        do { found.songs = tracks(try await songs) } catch { if found.isEmpty { throw error } }

        let matches = found.songs
        func named(_ title: String) -> Bool { title.localizedCaseInsensitiveCompare(text) == .orderedSame }
        found.top = found.artists.first { named($0.title) }
            ?? found.albums.first { album in named(album.title) && !matches.contains { named($0.title) } }
        if let top = found.top {
            found.topSongs = top.type == .artist
                ? await topSongs(by: top.browseId)
                : (try? await MusicRepository.album(top.browseId))?.songs ?? []
            if found.topSongs.isEmpty { found.top = nil }
        }
        return found
    }

    /// An artist's page only has five songs, without lengths; the list behind it has them all.
    private static func topSongs(by artist: String) async -> [Song] {
        guard let page = try? await MusicRepository.artist(artist) else { return [] }
        guard let more = page.moreSongsBrowseId, let all = try? await MusicRepository.playlist(more), !all.songs.isEmpty else { return page.songs }
        return all.songs
    }

    private static func items(_ page: SearchPage?) -> [BrowseItem] {
        var seen = Set<String>()
        return (page?.results ?? []).compactMap { if case .browse(let item) = $0, seen.insert(item.id).inserted { item } else { nil } }
    }

    private static func tracks(_ page: SearchPage?) -> [Song] {
        var seen = Set<String>()
        return (page?.results ?? []).compactMap { if case .song(let song) = $0, seen.insert(song.videoId).inserted { song } else { nil } }
    }
}

/// Everything a search found, kind by kind under the best match. A heading opens that kind's full list.
struct SearchOverview: View {
    var found: SearchFindings
    var onOpen: (SearchFilter) -> Void
    @Environment(PlayerController.self) private var player
    @State private var width: CGFloat = 900

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if let top = found.top { topMatch(top) } else if let best = found.songs.first { topSong(best) }
            shelf("Artists", .artists, found.artists) { ArtistCircle(item: $0) }
            shelf("Albums", .albums, found.albums) { ShelfCard(item: $0.card) }
            if found.top != nil, !found.songs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Songs", .songs)
                    grid(found.songs).padding(.horizontal, pageGutter - 8)
                }
            }
            shelf("Playlists", .playlists, found.playlists) { ShelfCard(item: $0.card) }
            shelf("Music Videos", .videos, found.videos) { video in
                ShelfCard(item: ShelfItem(title: video.title, subtitle: video.artist, thumbnailUrl: video.thumbnailUrl,
                                          videoId: video.videoId, isVideo: true), size: 240) {
                    RecentSearches.shared.record(video)
                    player.startRadio(video)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .padding(.vertical, 8)
    }

    /// The artist or album that was typed, ready to play, over its own songs.
    private func topMatch(_ top: BrowseItem) -> some View {
        card(queue: found.topSongs, listed: found.topSongs, source: top.title) {
            NavigationLink(value: Route.browse(top)) {
                HStack(spacing: 12) {
                    ArtworkView(url: Artwork.url(top.thumbnailUrl, size: 160), circle: top.type == .artist).frame(width: 48, height: 48)
                    Text(top.title).type(.titleLarge).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { RecentSearches.shared.record(top) })
        } buttons: {
            SongTileButton(symbol: "shuffle", label: "Shuffle") {
                player.play(found.topSongs.shuffled(), startAt: 0, source: top.title)
            }
        }
    }

    /// The song that fits best, over the others that match.
    private func topSong(_ best: Song) -> some View {
        card(queue: found.songs, listed: Array(found.songs.dropFirst()), source: "Search") {
            Button {
                RecentSearches.shared.record(best)
                player.play(found.songs, startAt: 0, source: "Search")
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: best.artwork(200), localFile: best.offlineArtwork).frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(best.title).type(.titleLarge).lineLimit(1)
                        Text([best.artist, best.albumName].compactMap { $0 }.joined(separator: " • "))
                            .type(.bodyMedium).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { SongMenuItems(song: best) }
        } buttons: {
            SongLikeButton(song: best)
            SongMoreButton(song: best)
            if found.songs.count > 1 {
                Button { onOpen(.songs) } label: {
                    Text("See All").font(.inter(13, .semibold)).padding(.horizontal, 16).frame(height: 32)
                        .background(.primary.opacity(0.12), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// `listed` is what shows under the heading; Play starts `queue`.
    private func card(queue: [Song], listed: [Song], source: String, @ViewBuilder heading: () -> some View,
                      @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                heading()
                Button { player.play(queue, startAt: 0, source: source) } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.inter(13, .semibold))
                        .foregroundStyle(Color.onSonoraAccent)
                        .padding(.horizontal, 16).frame(height: 32)
                        .background(Color.sonoraAccent, in: .capsule)
                }
                .buttonStyle(.plain)
                buttons()
            }
            .padding(.horizontal, 8).padding(.top, 4)
            grid(listed, queue: queue)
        }
        .padding(8)
        .background(.primary.opacity(0.07), in: .rect(cornerRadius: 14))
        .padding(.horizontal, pageGutter)
    }

    private func heading(_ title: LocalizedStringKey, _ filter: SearchFilter) -> some View {
        Button { onOpen(filter) } label: {
            HStack(spacing: 6) {
                Text(title).type(.titleLarge)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, pageGutter)
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(_ title: LocalizedStringKey, _ filter: SearchFilter, _ items: [Item],
                                                       @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading(title, filter)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) { ForEach(items) { card($0) } }
                        .padding(.horizontal, pageGutter)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    /// Three rows of as many columns as fit, read across.
    private func grid(_ songs: [Song], queue: [Song]? = nil) -> some View {
        let columns = min(max(Int((width - 2 * pageGutter) / 340), 1), 4)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 0) {
            ForEach(songs.prefix(columns * 3), id: \.videoId) { song in
                SongTile(song: song) {
                    RecentSearches.shared.record(song)
                    let all = queue ?? songs
                    player.play(all, startAt: all.firstIndex(of: song) ?? 0, source: "Search")
                }
            }
        }
    }
}

private extension BrowseItem {
    /// Without "Album •" or "Playlist •", which the heading has already said.
    var card: ShelfItem {
        let parts = subtitle.components(separatedBy: " • ")
        return ShelfItem(title: title, subtitle: parts.count > 1 ? parts.dropFirst().joined(separator: " • ") : subtitle,
                         thumbnailUrl: thumbnailUrl, browseId: browseId)
    }
}

private struct ArtistCircle: View {
    var item: BrowseItem

    var body: some View {
        NavigationLink(value: Route.browse(item)) {
            VStack(spacing: 10) {
                ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 360), circle: true).frame(width: 150, height: 150)
                Text(item.title).type(.titleMedium).lineLimit(1)
            }
            .frame(width: 150)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded { RecentSearches.shared.record(item) })
    }
}

/// A song with its length, download, like and menu in view.
private struct SongTile: View {
    var song: Song
    var action: () -> Void
    @Environment(PlayerController.self) private var player
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        let saved = downloads.isDownloaded(song)
        let busy = !saved && downloads.state(of: song) != nil
        HStack(spacing: 2) {
            ArtworkView(url: song.artwork(120), localFile: song.offlineArtwork).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.inter(13, .semibold)).lineLimit(1)
                Text([song.artist, song.albumName].compactMap { $0 }.joined(separator: " • "))
                    .font(.inter(12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            if let length = song.durationText {
                Text(length).font(.inter(12).monospacedDigit()).foregroundStyle(.secondary).padding(.trailing, 4)
            }
            SongTileButton(symbol: saved ? "checkmark" : "arrow.down", label: saved ? "Downloaded" : busy ? "Downloading…" : "Download") {
                downloads.download([song])
            }
            .disabled(saved || busy)
            SongLikeButton(song: song)
            SongMoreButton(song: song)
        }
        .padding(.vertical, 6).padding(.leading, 8).padding(.trailing, 4)
        .background(.primary.opacity(player.currentSong?.videoId == song.videoId ? 0.12 : 0), in: .rect(cornerRadius: 8))
        .contentShape(Rectangle())
        .rowHover()
        .onTapGesture(perform: action)
        // VoiceOver: the row plays its song; its small buttons stay reachable inside it.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play", action)
        .contextMenu { SongMenuItems(song: song) }
    }
}

private struct SongLikeButton: View {
    var song: Song
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let liked = library.isLiked(song)
        SongTileButton(symbol: liked ? "heart.fill" : "heart", label: liked ? "Remove from Liked" : "Like") { library.toggleLike(song) }
    }
}

private struct SongMoreButton: View {
    var song: Song

    var body: some View {
        Menu { SongMenuItems(song: song) } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle()).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .named("More")
    }
}

private struct SongTileButton: View {
    var symbol: String
    var label: LocalizedStringKey
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
