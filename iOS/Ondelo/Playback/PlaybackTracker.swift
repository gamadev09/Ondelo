import Foundation

/// Registers plays against the signed-in account's YouTube Music history,
/// mirroring Android's `PlaybackTracker.kt`:
/// - `videostatsPlaybackUrl` when a track starts playing (creates the history entry).
/// - `atrUrl` a few seconds in (confirms the play happened).
/// - `videostatsWatchtimeUrl` every 30s and once more when the track ends/changes.
actor PlaybackTracker {
    static let shared = PlaybackTracker()

    private static let reportIntervalSeconds = 30
    private static let openAttempts = 3
    private static let openRetryDelayNanoseconds: UInt64 = 2_000_000_000

    private struct Session {
        var videoId: String
        let cpn: String
        let tracking: PlaybackTracking
        var reportedSeconds: Int = 0
        var flushingTo: Int = 0
        var atrSent: Bool = false
    }

    private var session: Session?
    private var opening: String?

    private static func isValidVideoId(_ id: String) -> Bool {
        guard id.count == 11 else { return false }
        return id.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)   // 0-9
            || (byte >= 65 && byte <= 90) // A-Z
            || (byte >= 97 && byte <= 122) // a-z
            || byte == 95 // _
            || byte == 45 // -
        }
    }

    /// Call when `videoId` becomes audible. Safe to call repeatedly on pause/resume.
    func onPlaying(videoId: String) async {
        guard Self.isValidVideoId(videoId) else { return }
        guard await InnerTube.shared.isSignedIn else { return }
        guard session?.videoId != videoId && opening != videoId else { return }

        opening = videoId
        defer {
            if opening == videoId { opening = nil }
        }

        for attempt in 0..<Self.openAttempts {
            guard opening == videoId else { return }
            do {
                if try await open(videoId: videoId) {
                    return
                }
            } catch {
                playbackLog.error("history registration failed for \(videoId, privacy: .public) (attempt \(attempt + 1)/\(Self.openAttempts)): \(error.localizedDescription, privacy: .public)")
            }
            if attempt < Self.openAttempts - 1 {
                try? await Task.sleep(nanoseconds: Self.openRetryDelayNanoseconds)
            }
        }
    }

    /// Reports periodic watchtime and the one-shot `atr` ping.
    func onProgress(videoId: String, positionSeconds: Int) async {
        guard var current = session, current.videoId == videoId else { return }
        let clamped = max(0, positionSeconds)

        if !current.atrSent && clamped >= current.tracking.atrAfterSeconds {
            current.atrSent = true
            session = current
            if let atrUrl = current.tracking.atrUrl {
                _ = try? await InnerTube.shared.pingAtr(baseUrl: atrUrl, cpn: current.cpn)
            }
        }

        guard let latest = session, latest.videoId == videoId else { return }
        let watermark = max(latest.reportedSeconds, latest.flushingTo)
        guard clamped - watermark >= Self.reportIntervalSeconds else { return }

        await flush(videoId: videoId, cpn: latest.cpn, watchtimeUrl: latest.tracking.watchtimeUrl,
                    seconds: clamped, final: false)
    }

    /// Flushes final watchtime for the previous track and clears the active session.
    func onTrackChanged(positionSeconds: Int) async {
        guard let closing = session else {
            opening = nil
            return
        }
        session = nil
        opening = nil
        await flush(videoId: closing.videoId, cpn: closing.cpn, watchtimeUrl: closing.tracking.watchtimeUrl,
                    seconds: max(0, positionSeconds), final: true)
    }

    /// Closes out the current play when the queue finishes or repeats.
    func onPlaybackFinished(positionSeconds: Int) async {
        guard let closing = session else {
            opening = nil
            return
        }
        session = nil
        opening = nil
        await flush(videoId: closing.videoId, cpn: closing.cpn, watchtimeUrl: closing.tracking.watchtimeUrl,
                    seconds: max(0, positionSeconds), final: true)
    }

    /// Returns `true` when settled (opened or declined), `false` when worth retrying.
    private func open(videoId: String) async throws -> Bool {
        guard let sts = await InnerTube.shared.signatureTimestamp() else {
            playbackLog.error("no signature timestamp yet; retrying history for \(videoId, privacy: .public)")
            return false
        }
        guard let tracking = try await InnerTube.shared.playbackTracking(videoId: videoId, signatureTimestamp: sts) else {
            return true
        }
        let cpn = InnerTube.newCpn()
        let status = try await InnerTube.shared.pingPlayback(baseUrl: tracking.playbackUrl, cpn: cpn)
        session = Session(videoId: videoId, cpn: cpn, tracking: tracking)
        playbackLog.info("history entry created for \(videoId, privacy: .public) (HTTP \(status))")
        return true
    }

    private func flush(videoId: String, cpn: String, watchtimeUrl: String?, seconds: Int, final: Bool) async {
        guard let watchtimeUrl else { return }
        if !final {
            guard var current = session, current.videoId == videoId, seconds > current.reportedSeconds else { return }
            current.flushingTo = max(current.flushingTo, seconds)
            session = current
        }
        let status = try? await InnerTube.shared.pingWatchtime(baseUrl: watchtimeUrl, cpn: cpn,
                                                               seconds: seconds, final: final)
        if !final, var current = session, current.videoId == videoId {
            current.reportedSeconds = max(current.reportedSeconds, seconds)
            session = current
        }
        if let status {
            playbackLog.info("watchtime \(seconds)s reported for \(videoId, privacy: .public)\(final ? " (final)" : "", privacy: .public) (HTTP \(status))")
        }
    }
}
