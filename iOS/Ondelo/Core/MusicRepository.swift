import Foundation

/// The catalogue as screens see it — the Swift counterpart of `YtMusicRepository`.
enum MusicRepository {
    private static var api: InnerTube { InnerTube.shared }

    static func home() async throws -> HomeFeed {
        InnerTubeParser.parseHome(try await api.browse("FEmusic_home"))
    }

    static func homeMore(_ token: String) async throws -> HomeFeed {
        InnerTubeParser.parseHomeContinuation(try await api.browseContinuation(token))
    }

    static func moods() async throws -> [MoodGenreSection] {
        InnerTubeParser.parseMoods(try await api.browse("FEmusic_moods_and_genres"))
    }

    static func shelves(browseId: String, params: String? = nil) async throws -> [HomeShelf] {
        InnerTubeParser.parseShelves(try await api.browse(browseId, params: params))
    }

    static func newReleases() async throws -> [HomeShelf] {
        try await shelves(browseId: "FEmusic_new_releases")
    }

    static func charts() async throws -> [HomeShelf] {
        try await shelves(browseId: "FEmusic_charts")
    }

    static func search(_ query: String, filter: SearchFilter) async throws -> SearchPage {
        InnerTubeParser.parseSearch(try await api.search(query, params: filter.params),
                                    includeVideos: filter == .videos)
    }

    static func searchMore(_ token: String, filter: SearchFilter) async throws -> SearchPage {
        InnerTubeParser.parseSearch(try await api.searchContinuation(token), includeVideos: filter == .videos)
    }

    static func suggestions(_ input: String) async throws -> [String] {
        InnerTubeParser.parseSuggestions(try await api.searchSuggestions(input))
    }

    /// An album, with its full track list read off the backing playlist when
    /// the album page only shows a preview.
    static func album(_ browseId: String) async throws -> CollectionPage {
        var page = InnerTubeParser.parseCollection(try await api.browse(browseId), isAlbum: true)
        page.isOwned = false
        if page.songs.isEmpty, let playlistId = page.playlistId {
            let full = InnerTubeParser.parseCollection(try await api.browse("VL" + playlistId), isAlbum: true)
            page.songs = full.songs.map { song in
                var s = song
                s.albumId = browseId
                s.albumName = page.title
                if s.thumbnailUrl == nil { s.thumbnailUrl = page.thumbnailUrl }
                return s
            }
        }
        page.songs = page.songs.map { song in
            var s = song
            if s.albumId == nil { s.albumId = browseId }
            if s.albumName == nil { s.albumName = page.title }
            return s
        }
        return page
    }

    static func playlist(_ browseId: String) async throws -> CollectionPage {
        let id = browseId.hasPrefix("VL") || browseId.hasPrefix("FE") ? browseId : "VL" + browseId
        var page = InnerTubeParser.parseCollection(try await api.browse(id))
        if page.playlistId == nil, id.hasPrefix("VL") { page.playlistId = String(id.dropFirst(2)) }
        // Likes and library feeds aren't edited through edit_playlist.
        if id == "VLLM" || id.hasPrefix("FE") || id.hasPrefix("VLRD") { page.isOwned = false }
        return page
    }

    static func playlistMore(_ token: String) async throws -> (songs: [Song], continuation: String?) {
        InnerTubeParser.parseCollectionContinuation(try await api.browseContinuation(token))
    }

    static func artist(_ browseId: String) async throws -> ArtistPage {
        InnerTubeParser.parseArtist(try await api.browse(browseId))
    }

    /// The radio queue that follows [song], with [song] first.
    static func radio(for song: Song) async throws -> [Song] {
        let queue = InnerTubeParser.parseWatchQueue(try await api.next(videoId: song.videoId))
        return [song] + queue.filter { $0.videoId != song.videoId }
    }

    static func watchPlaylist(_ target: WatchTarget) async throws -> [Song] {
        InnerTubeParser.parseWatchQueue(
            try await api.nextPlaylist(target.playlistId, videoId: target.videoId, params: target.params)
        )
    }

    // MARK: Signed-in library

    static func likedSongs() async throws -> CollectionPage { try await playlist("VLLM") }

    static func libraryPlaylists() async throws -> [ShelfItem] {
        InnerTubeParser.parseLibraryItems(try await api.browse("FEmusic_liked_playlists"))
    }

    static func libraryAlbums() async throws -> [ShelfItem] {
        InnerTubeParser.parseLibraryItems(try await api.browse("FEmusic_liked_albums"))
    }

    static func libraryArtists() async throws -> [ShelfItem] {
        InnerTubeParser.parseLibraryItems(try await api.browse("FEmusic_library_corpus_track_artists"))
    }

    static func librarySubscriptions() async throws -> [ShelfItem] {
        InnerTubeParser.parseLibraryItems(try await api.browse("FEmusic_library_corpus_artists"))
    }

    /// Songs saved to the account library (not the same list as likes).
    static func librarySongs() async throws -> CollectionPage {
        var page = try await playlist("FEmusic_liked_videos")
        if page.title.isEmpty { page.title = "Songs" }
        return page
    }

    /// The account's own playlists — the ones songs can be added to.
    static func editablePlaylists() async throws -> [ShelfItem] {
        try await libraryPlaylists().filter { item in
            guard let id = item.browseId else { return false }
            return id.hasPrefix("VLPL") || id.hasPrefix("PL")
        }
    }

    /// "Your mixes": My Supermix, Discover mix, Replay mix and friends.
    static func mixes() async throws -> [ShelfItem] {
        var seen = Set<String>()
        return InnerTubeParser.parseTwoRowItemsDeep(try await api.browse("FEmusic_mixed_for_you"))
            .filter { seen.insert($0.id).inserted }
    }

    static func history() async throws -> [RemoteHistorySection] {
        InnerTubeParser.parseHistory(try await api.browse("FEmusic_history"))
    }

    /// Every song the account has liked, following continuations.
    static func allLikedSongs(limit: Int = 1000) async throws -> [Song] {
        var page = try await likedSongs()
        var songs = page.songs
        while let token = page.continuation, songs.count < limit {
            let more = try await playlistMore(token)
            songs += more.songs
            page.continuation = more.continuation
        }
        return songs
    }

    static func account() async throws -> Account? {
        InnerTubeParser.parseAccount(try await api.accountMenu())
    }
}
