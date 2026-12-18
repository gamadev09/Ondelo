import Foundation

/// A speaker on the network that plays the songs itself (Chromecast, DLNA),
/// in place of this device's audio engine.
@MainActor
protocol RemoteOutput: AnyObject {
    var name: String { get }
    var isPlaying: Bool { get }
    var position: Double? { get }
    var duration: Double? { get }
    /// The speaker's own level, 0–1; nil until it has said.
    var volume: Double? { get }

    /// Something changed by itself: someone used the speaker's buttons, or it reported its volume.
    var onChange: (() -> Void)? { get set }
    var onEnded: (() -> Void)? { get set }
    var onFailed: ((Error) -> Void)? { get set }
    /// The speaker went away.
    var onLost: (() -> Void)? { get set }

    /// Gets a song ready; it starts on [play].
    func load(_ source: AudioEngine.Source, song: Song?, at seconds: Double)
    func play()
    func pause()
    func seek(to seconds: Double)
    func stop()
    func setVolume(_ volume: Double)
    func disconnect()
}
