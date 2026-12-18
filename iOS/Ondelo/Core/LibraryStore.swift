import Foundation
import Observation

/// Everything the app keeps on the device: liked songs, local playlists,
/// listening history and search history. Stored as JSON in Application Support.
@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    private(set) var liked: [Song] = []
    private(set) var playlists: [LocalPlaylist] = []
    private(set) var history: [HistoryEntry] = []
    private(set) var searches: [String] = []
    /// Artists, albums and playlists added with +, newest first.
    private(set) var saved: [SavedPage] = []

    private struct Snapshot: Codable {
        var liked: [Song]
        var playlists: [LocalPlaylist]
        var history: [HistoryEntry]
        var searches: [String]
        /// Missing in libraries written before it existed.
        var saved: [SavedPage]?
    }

    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file), let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            liked = snap.liked
            playlists = snap.playlists
            history = snap.history
            searches = snap.searches
            saved = snap.saved ?? []
        }
    }

    private func persist() {
        let snap = Snapshot(liked: liked, playlists: playlists, history: history, searches: searches, saved: saved)
        let file = self.file
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snap) { try? data.write(to: file, options: .atomic) }
        }
    }

    // MARK: Saved pages

    func isSaved(_ browseId: String) -> Bool { saved.contains { $0.browseId == browseId } }

    /// Adds or removes a page; returns whether it's in the library now.
    @discardableResult
    func toggleSaved(_ page: SavedPage) -> Bool {
        let adding = !isSaved(page.browseId)
        if adding { saved.insert(page, at: 0) } else { saved.removeAll { $0.browseId == page.browseId } }
        persist()
        return adding
    }

    // MARK: Likes

    func isLiked(_ song: Song) -> Bool { liked.contains { $0.videoId == song.videoId } }

    func toggleLike(_ song: Song) {
        if let index = liked.firstIndex(where: { $0.videoId == song.videoId }) {
            liked.remove(at: index)
        } else {
            liked.insert(song, at: 0)
        }
        persist()
        let nowLiked = isLiked(song)
        guard song.isYouTube else { return }
        Task { try? await InnerTube.shared.like(song.videoId, liked: nowLiked) }
    }

    /// Folds the account's YouTube Music likes into the local list. Local
    /// likes the account doesn't have are kept; nothing is ever dropped here.
    func mergeRemoteLikes(_ remote: [Song]) {
        let local = Set(liked.map(\.videoId))
        let added = remote.filter { !local.contains($0.videoId) }
        guard !added.isEmpty else { return }
        liked.append(contentsOf: added)
        persist()
    }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(_ name: String, songs: [Song] = []) -> LocalPlaylist {
        let playlist = LocalPlaylist(name: name, songs: songs)
        playlists.insert(playlist, at: 0)
        persist()
        return playlist
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name
        persist()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        persist()
    }

    func add(_ songs: [Song], to id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let existing = Set(playlists[i].songs.map(\.videoId))
        playlists[i].songs.append(contentsOf: songs.filter { !existing.contains($0.videoId) })
        persist()
    }

    func remove(at offsets: IndexSet, from id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].songs.remove(atOffsets: offsets)
        persist()
    }

    func move(from source: IndexSet, to destination: Int, in id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].songs.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func playlist(_ id: UUID) -> LocalPlaylist? { playlists.first { $0.id == id } }

    // MARK: History

    func recordPlay(_ song: Song) {
        guard AppSettings.shared.keepHistory else { return }
        if let last = history.first, last.song.videoId == song.videoId,
           Date().timeIntervalSince(last.playedAt) < 60 { return }
        history.insert(HistoryEntry(song: song, playedAt: Date()), at: 0)
        // Long enough for a year of Replay.
        if history.count > 20_000 { history.removeLast(history.count - 20_000) }
        persist()
    }

    func removeHistory(_ entry: HistoryEntry) {
        history.removeAll { $0.id == entry.id }
        persist()
    }

    func clearHistory() {
        history.removeAll()
        persist()
    }

    /// Adds a backup's contents to what's here (nothing is removed).
    func merge(_ backup: SonoraBackup) {
        let likedIds = Set(liked.map(\.videoId))
        liked += backup.liked.filter { !likedIds.contains($0.videoId) }
        let playlistIds = Set(playlists.map(\.id))
        playlists += backup.playlists.filter { !playlistIds.contains($0.id) }
        let historyIds = Set(history.map(\.id))
        history = (history + backup.history.filter { !historyIds.contains($0.id) }).sorted { $0.playedAt > $1.playedAt }
        let known = Set(searches.map { $0.lowercased() })
        searches += backup.searches.filter { !known.contains($0.lowercased()) }
        persist()
    }

    // MARK: Search history

    func recordSearch(_ query: String) {
        guard AppSettings.shared.saveSearchHistory else { return }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        searches.insert(q, at: 0)
        if searches.count > 30 { searches.removeLast(searches.count - 30) }
        persist()
    }

    func removeSearch(_ query: String) {
        searches.removeAll { $0 == query }
        persist()
    }

    func clearSearches() {
        searches.removeAll()
        persist()
    }
}
