import Foundation

struct QueueItemSnapshot: Codable, Hashable, Identifiable {
    var videoId: String
    var title: String
    var artist: String
    var id: String { videoId }
}

/// What's playing, shared from the app to its widgets through the App Group.
struct NowPlayingSnapshot: Codable, Hashable {
    var videoId: String
    var title: String
    var artist: String
    var isPlaying: Bool
    var elapsed: Double
    var duration: Double
    var updated: Date
    /// Hex colour taken from the artwork, for the widget background.
    var tint: String?
    /// Upcoming queue tracks shown in Large and Extra Large widgets.
    var upNext: [QueueItemSnapshot]

    init(videoId: String, title: String, artist: String, isPlaying: Bool,
         elapsed: Double, duration: Double, updated: Date, tint: String? = nil,
         upNext: [QueueItemSnapshot] = []) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.duration = duration
        self.updated = updated
        self.tint = tint
        self.upNext = upNext
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        isPlaying = try c.decode(Bool.self, forKey: .isPlaying)
        elapsed = try c.decode(Double.self, forKey: .elapsed)
        duration = try c.decode(Double.self, forKey: .duration)
        updated = try c.decode(Date.self, forKey: .updated)
        tint = try c.decodeIfPresent(String.self, forKey: .tint)
        upNext = try c.decodeIfPresent([QueueItemSnapshot].self, forKey: .upNext) ?? []
    }
}

enum SharedStore {
    static let appGroup = "group.com.music.gamadev09.ondelo"

    static var container: URL? {
        #if os(macOS)
        // The Mac app has no widget yet, so there is nobody to share with.
        nil
        #else
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        #endif
    }

    static var snapshotURL: URL? { container?.appendingPathComponent("nowplaying.json") }
    static var artworkURL: URL? { container?.appendingPathComponent("nowplaying.jpg") }

    static func read() -> NowPlayingSnapshot? {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    }

    static func write(_ snapshot: NowPlayingSnapshot?) {
        guard let url = snapshotURL else { return }
        if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
