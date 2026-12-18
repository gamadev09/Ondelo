import Foundation
import Observation
import WatchConnectivity

struct WatchTrackItem: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
}

/// Minimalist watchOS WatchConnectivity client for Ondelo 1.0.
@Observable
@MainActor
final class WatchSessionManager: NSObject, WCSessionDelegate {
    static let shared = WatchSessionManager()

    var title: String = ""
    var artist: String = ""
    var videoId: String = ""
    var isPlaying: Bool = false
    var isLiked: Bool = false
    var progress: Double = 0.0
    var crownVolume: Double = 0.7
    var upNext: [WatchTrackItem] = []

    var hasTrack: Bool { !title.isEmpty }

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func send(_ command: String) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["command": command], replyHandler: nil, errorHandler: nil)
    }

    private func apply(_ payload: [String: Any]) {
        if let t = payload["title"] as? String { title = t }
        if let a = payload["artist"] as? String { artist = a }
        if let v = payload["videoId"] as? String { videoId = v }
        if let p = payload["isPlaying"] as? Bool { isPlaying = p }
        if let l = payload["isLiked"] as? Bool { isLiked = l }
        if let prog = payload["progress"] as? Double { progress = min(max(prog, 0), 1) }
        if let rawQueue = payload["queue"] as? [[String: String]] {
            upNext = rawQueue.compactMap { row in
                guard let id = row["id"], let t = row["title"] else { return nil }
                return WatchTrackItem(id: id, title: t, artist: row["artist"] ?? "")
            }
        }
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.apply(session.receivedApplicationContext)
            self.send("sync")
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(applicationContext) }
    }
}
