#if canImport(WatchConnectivity) && os(iOS)
import Foundation
import WatchConnectivity

/// Bridges PlayerController.shared & LibraryStore.shared with the Ondelo Apple Watch companion.
@MainActor
final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func pushNowPlaying() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let player = PlayerController.shared
        let song = player.currentSong
        let queuePayload: [[String: String]] = player.upNext.prefix(20).map { item in
            [
                "id": item.song.videoId,
                "title": item.song.title,
                "artist": item.song.artist,
            ]
        }
        let context: [String: Any] = [
            "title": song?.title ?? "",
            "artist": song?.artist ?? "",
            "videoId": song?.videoId ?? "",
            "isPlaying": player.isPlaying,
            "isLiked": song.map { LibraryStore.shared.isLiked($0) } ?? false,
            "progress": player.duration > 0 ? (player.currentTime / player.duration) : 0.0,
            "queue": queuePayload,
        ]
        try? WCSession.default.updateApplicationContext(context)
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in self.pushNowPlaying() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let cmd = message["command"] as? String else { return }
        Task { @MainActor in
            let player = PlayerController.shared
            switch cmd {
            case "togglePlay": player.togglePlayPause()
            case "next": player.next()
            case "previous": player.previous()
            case "toggleLike":
                if let song = player.currentSong { LibraryStore.shared.toggleLike(song) }
            case "sync":
                break
            default:
                break
            }
            self.pushNowPlaying()
        }
    }
}
#endif
