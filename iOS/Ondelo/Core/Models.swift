import Foundation

/// A playable YouTube Music track — the Swift twin of the shared Kotlin `Song`.
struct Song: Codable, Hashable, Identifiable {
    var videoId: String
    var title: String
    var artist: String
    var thumbnailUrl: String?
    var durationText: String?
    var artistId: String?
    var albumId: String?
    var albumName: String?
    var isVideo: Bool = false
    /// Identity within one YouTube playlist, needed to remove a row from it.
    var setVideoId: String?
    /// File name inside the Downloads folder, when the song is saved offline.
    var localFile: String?
    /// "Remove from history" token on an account-history row.
    var feedbackToken: String?

    /// Where a non-YouTube track lives: a stream URL (JioSaavn) or a path (WebDAV).
    var sourceURL: String?
    /// What an addon's row says it can be played at ("Dolby Atmos", "Hi-Res Lossless", "Lossless").
    var sourceQuality: String?

    var id: String { videoId }

    /// Which catalogue the track comes from, by id prefix.
    var source: SourceKind { SourceKind.of(videoId) }
    var isYouTube: Bool { source == .youtube }

    var durationSeconds: Double? {
        guard let text = durationText else { return nil }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    func artwork(_ size: Int) -> URL? { Artwork.url(thumbnailUrl, size: size) }
}

enum SourceKind: String, Codable, Hashable, CaseIterable {
    case youtube = "YouTube Music"
    case local = "On This iPhone"
    case webdav = "WebDAV"
    case jiosaavn = "JioSaavn"
    case addon = "Addon"

    static func of(_ id: String) -> SourceKind {
        if id.hasPrefix("local:") { return .local }
        if id.hasPrefix("dav:") { return .webdav }
        if id.hasPrefix("saavn:") { return .jiosaavn }
        if id.hasPrefix("addon:") { return .addon }
        return .youtube
    }
}

enum BrowseType: String, Codable, Hashable {
    case album, artist, playlist, other

    static func of(browseId: String?) -> BrowseType {
        guard let id = browseId else { return .other }
        if id.hasPrefix("MPRE") || id.hasPrefix("OLAK") { return .album }
        if id.hasPrefix("UC") || id.hasPrefix("FEmusic_library_privately_owned_artist") { return .artist }
        if id.hasPrefix("VL") || id.hasPrefix("PL") || id.hasPrefix("RD") || id.hasPrefix("LM") { return .playlist }
        return .other
    }
}

/// A browsable destination: album, artist or playlist.
struct BrowseItem: Hashable, Identifiable {
    var browseId: String
    var title: String
    var subtitle: String
    var thumbnailUrl: String?
    var type: BrowseType
    var params: String? = nil

    var id: String { browseId }
}

/// An artist, album or playlist added to the library with +.
struct SavedPage: Codable, Hashable, Identifiable {
    var browseId: String
    var title: String
    var subtitle: String
    var thumbnailUrl: String?
    /// "artist", "album" or "playlist".
    var kind: String

    var id: String { browseId }
    var item: BrowseItem {
        BrowseItem(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnailUrl,
                   type: kind == "artist" ? .artist : kind == "album" ? .album : .playlist)
    }
}

/// One card on a shelf — either a track to play or a page to open.
struct ShelfItem: Hashable, Identifiable {
    var title: String
    var subtitle: String
    var thumbnailUrl: String?
    var videoId: String?
    var browseId: String?
    var isVideo: Bool = false

    var id: String { browseId ?? videoId ?? title }

    var asSong: Song? {
        guard let videoId else { return nil }
        let artist = subtitle.components(separatedBy: " • ").first { part in
            !["song", "video", "single", "album", "ep"].contains(part.lowercased())
        } ?? subtitle
        return Song(videoId: videoId, title: title, artist: artist, thumbnailUrl: thumbnailUrl, isVideo: isVideo)
    }

    var asBrowse: BrowseItem? {
        guard let browseId else { return nil }
        return BrowseItem(browseId: browseId, title: title, subtitle: subtitle,
                          thumbnailUrl: thumbnailUrl, type: BrowseType.of(browseId: browseId))
    }
}

struct HomeShelf: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var strapline: String = ""
    var items: [ShelfItem]
    var moreBrowseId: String? = nil
    var moreParams: String? = nil

    /// Rows of tracks read best as a list; albums and playlists as cards.
    var isTrackList: Bool { items.allSatisfy { $0.videoId != nil && $0.browseId == nil } }
}

struct HomeFeed {
    var shelves: [HomeShelf]
    var continuation: String?
}

enum SearchResult: Identifiable, Hashable {
    case song(Song)
    case browse(BrowseItem)

    var id: String {
        switch self {
        case .song(let s): return "v:" + s.videoId
        case .browse(let b): return "b:" + b.browseId
        }
    }
}

enum SearchFilter: String, CaseIterable, Identifiable {
    case all = "All", songs = "Songs", videos = "Videos", albums = "Albums", artists = "Artists", playlists = "Playlists"

    var id: String { rawValue }

    var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQChAFEAMQBA=="
        case .videos: return "EgWKAQIQAWoKEAkQChAFEAMQBA=="
        case .albums: return "EgWKAQIYAWoKEAkQChAFEAMQBA=="
        case .artists: return "EgWKAQIgAWoKEAkQChAFEAMQBA=="
        case .playlists: return "EgWKAQIoAWoKEAkQChAFEAMQBA=="
        }
    }
}

struct SearchPage {
    var results: [SearchResult]
    var continuation: String?
}

/// A playable seed for a watch queue (artist Mix / Shuffle buttons).
struct WatchTarget: Hashable {
    var videoId: String?
    var playlistId: String
    var params: String?
}

struct ArtistPage {
    var name: String
    var thumbnailUrl: String?
    var subscribers: String?
    var description: String?
    var songs: [Song]
    var moreSongsBrowseId: String?
    var shelves: [HomeShelf]
    var radio: WatchTarget?
    var shuffle: WatchTarget?
}

/// An album or playlist page.
struct CollectionPage {
    var title: String
    var subtitle: String
    var thumbnailUrl: String?
    var description: String?
    var songs: [Song]
    var playlistId: String?
    var continuation: String?
    /// The signed-in account owns it, so rows can be removed and it can be renamed.
    var isOwned = false
}

struct MoodGenre: Hashable, Identifiable {
    var title: String
    var browseId: String
    var params: String?
    var color: UInt32?
    var id: String { browseId + (params ?? "") }
}

struct MoodGenreSection: Identifiable, Hashable {
    var title: String
    var items: [MoodGenre]
    var id: String { title }
}

struct Account: Codable, Hashable {
    var name: String
    var handle: String?
    var avatarUrl: String?
}

/// A playlist kept on the device, independent of any YouTube account.
struct LocalPlaylist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var songs: [Song] = []
    var created = Date()
}

/// One dated section of the account's YouTube Music history ("Today", "Yesterday"…).
struct RemoteHistorySection: Identifiable, Hashable {
    var title: String
    var songs: [Song]
    var id: String { title }
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var song: Song
    var playedAt: Date
}
