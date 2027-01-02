import Foundation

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
