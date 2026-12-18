import Foundation

/// What Chromecast and DLNA sessions share: the song being lent, where it's up
/// to between the speaker's reports, and telling the end of a song from a stop.
@MainActor
class RemoteSession: RemoteOutput {
    let name: String
    private(set) var isPlaying = false
    private(set) var duration: Double?
    private(set) var volume: Double?

    var onChange: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailed: ((Error) -> Void)?
    var onLost: (() -> Void)?

    struct Media {
        var source: AudioEngine.Source
        var song: Song?
    }

    let server = MediaServer()
    private var media: Media?
    /// Last known place in the song, and when it was true.
    private var mark: (at: Double, time: Date) = (0, .now)
    /// The speaker has the song (it's only sent once it should play).
    private var sent = false
    /// The speaker is moving, not buffering.
    private var running = false
    private var settling = Date.distantPast
    private var closed = false
    private var sending: Task<Void, Never>?

    init(name: String) { self.name = name }

    // MARK: For each protocol to fill in

    func send(_ media: Media, at seconds: Double) async throws {}
    func sendPlay() async throws {}
    func sendPause() async throws {}
    func sendSeek(_ seconds: Double) async throws {}
    func sendVolume(_ volume: Double) async throws {}
    func close() async {}

    // MARK: RemoteOutput

    var position: Double? {
        guard media != nil else { return nil }
        let moved = isPlaying && running ? Date().timeIntervalSince(mark.time) : 0
        return min(mark.at + moved, duration ?? .infinity)
    }

    func load(_ source: AudioEngine.Source, song: Song?, at seconds: Double) {
        media = Media(source: source, song: song)
        duration = song?.durationSeconds
        mark = (seconds, .now)
        sent = false
        running = false
        isPlaying = false
    }

    func play() {
        guard let media else { return }
        isPlaying = true
        if sent {
            mark.time = .now
            enqueue { try await self.sendPlay() }
        } else {
            sent = true
            running = false
            let at = mark.at
            enqueue { try await self.send(media, at: at) }
        }
    }

    func pause() {
        mark = (position ?? 0, .now)
        isPlaying = false
        if sent { enqueue { try await self.sendPause() } }
    }

    func seek(to seconds: Double) {
        mark = (seconds, .now)
        settling = Date().addingTimeInterval(1.5)
        if sent { enqueue { try await self.sendSeek(seconds) } }
    }

    func stop() {
        guard media != nil else { return }
        if sent, isPlaying { enqueue { try await self.sendPause() } }
        media = nil
        sent = false
        isPlaying = false
    }

    private var volumeTask: Task<Void, Never>?

    func setVolume(_ level: Double) {
        volume = min(max(level, 0), 1)
        volumeTask?.cancel()
        volumeTask = Task {
            // A drag moves it many times a second; send where it lands.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let volume else { return }
            try? await sendVolume(volume)
        }
    }

    func disconnect() {
        guard !closed else { return }
        closed = true
        sending?.cancel()
        Task {
            await close()
            server.stop()
        }
    }

    /// Commands go one at a time, in order.
    private func enqueue(_ work: @escaping () async throws -> Void) {
        let previous = sending
        sending = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do { try await work() } catch is CancellationError {} catch {
                playbackLog.error("\(self.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                if !closed, media != nil { onFailed?(error) }
            }
        }
    }

    // MARK: Reports from the speaker

    func report(playing: Bool, buffering: Bool, at seconds: Double, duration length: Double?) {
        guard media != nil, sent else { return }
        if let length, length > 0 { duration = length }
        running = playing && !buffering
        if Date() > settling { mark = (seconds, .now) }
        let now = playing || buffering
        if now != isPlaying, Date() > settling {
            isPlaying = now
            onChange?()
        }
    }

    func report(volume level: Double) {
        guard volumeTask == nil || volume == nil, level != volume else { volumeTask = nil; return }
        volume = level
        onChange?()
    }

    func reportEnded() {
        guard sent, media != nil else { return }
        sent = false
        isPlaying = false
        mark = (0, .now)
        onEnded?()
    }

    func reportLost() {
        guard !closed else { return }
        SpeakerBrowser.shared.forgetConnection()
        onLost?()
    }

    func reportFailure(_ error: Error) {
        sent = false
        onFailed?(error)
    }
}
