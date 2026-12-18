import AVFoundation
import Foundation

/// The audio path: two decks (player node → per-deck mixer) into a shared
/// bus → time-pitch (speed) → 7-band EQ → output. Local files only; an HLS
/// stream that couldn't be fetched as a file plays through a plain AVPlayer
/// instead, without effects.
///
/// - Gapless: the next file is queued on the same deck right behind the
///   current one, so there is no gap at all between them.
/// - Crossfade / AutoMix: the next file starts on the other deck and the two
///   are faded with equal-power curves. With a clear beat in both, AutoMix
///   lines the beats up too (`mix`).
///
/// Counterpart of the Android `CrossfadeController`, `EqualizerProcessor`
/// and `LoudnessProcessor`.
@MainActor
final class AudioEngine {
    enum Source {
        case file(URL)
        case stream(URL)
    }

    /// The current track played to its end with nothing queued behind it.
    var onEnded: (() -> Void)?
    /// Playback moved on to the queued next track (gapless or crossfade).
    var onAdvanced: (() -> Void)?
    var onFailed: ((Error) -> Void)?
    var onStateChange: (() -> Void)?

    private(set) var isPlaying = false
    private(set) var isFallback = false
    /// A network speaker playing instead of the engine, when one is connected.
    private(set) var remote: RemoteOutput?
    /// Songs can be joined and faded here (not while streaming or on a network speaker).
    var canMix: Bool { !isFallback && remote == nil }

    var rate: Float = 1 {
        didSet {
            timePitch.rate = rate
            if isFallback, isPlaying { fallback.rate = rate }
        }
    }

    /// Master level (the sleep timer fades this).
    var masterVolume: Float = 1 { didSet { applyVolume() } }
    /// The volume the listener set in the app (the Mac's slider; iOS leaves it at 1).
    var userVolume: Float = 1 { didSet { applyVolume() } }

    private func applyVolume() {
        engine.mainMixerNode.outputVolume = masterVolume * userVolume
        fallback.volume = masterVolume * userVolume * fallbackGain
    }

    private final class Deck: @unchecked Sendable {
        struct Segment {
            var file: AVAudioFile
            var startFrame: AVAudioFramePosition
            var frameCount: AVAudioFramePosition
            /// The node's sample time at which this segment begins.
            var nodeStart: AVAudioFramePosition
            var gain: Float
        }

        let node = AVAudioPlayerNode()
        /// Sing mode: the vocal stem, beside the instrumental playing on [node].
        let vocals = AVAudioPlayerNode()
        let mixer = AVAudioMixerNode()
        /// AutoMix: this deck's own speed, and its bass, while two songs overlap.
        let tempo = AVAudioUnitTimePitch()
        let bass = AVAudioUnitEQ(numberOfBands: 1)
        var segments: [Segment] = []
        var token = 0
        var format: AVAudioFormat?
        var pausedPosition: Double?
        /// The last position read while rendering: all that's left once a route change has stopped the engine.
        var lastPosition: Double = 0
        /// The node lost its schedule (engine torn down); rebuild it on play.
        var needsReschedule = false
        /// Set while the track plays as stems: the vocal file, and the
        /// original file to go back to.
        var stems: (vocals: AVAudioFile, original: AVAudioFile)?
        var vocalFormat: AVAudioFormat?

        var current: Segment? { segments.first }
    }

    private let engine = AVAudioEngine()
    private let bus = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 7)
    private let decks = [Deck(), Deck()]
    private var active = 0
    private var fadeTask: Task<Void, Never>?
    private let fallback = AVPlayer()
    private var fallbackGain: Float = 1
    private var fallbackEnd: NSObjectProtocol?
    private var fallbackStatus: NSKeyValueObservation?

    static let eqFrequencies: [Float] = [60, 150, 400, 1000, 2500, 6000, 14000]

    init() {
        engine.attach(bus)
        engine.attach(timePitch)
        engine.attach(eq)
        for deck in decks {
            engine.attach(deck.node)
            engine.attach(deck.vocals)
            engine.attach(deck.mixer)
            engine.attach(deck.tempo)
            engine.attach(deck.bass)
            engine.connect(deck.mixer, to: deck.tempo, format: nil)
            engine.connect(deck.tempo, to: deck.bass, format: nil)
            engine.connect(deck.bass, to: bus, format: nil)
            deck.bass.bands[0].filterType = .lowShelf
            deck.bass.bands[0].frequency = 180
            deck.bass.bands[0].bypass = false
            resetMix(deck)
        }
        engine.connect(bus, to: timePitch, format: nil)
        engine.connect(timePitch, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        for (index, band) in eq.bands.enumerated() {
            band.frequency = Self.eqFrequencies[index]
            band.filterType = index == 0 ? .lowShelf : index == 6 ? .highShelf : .parametric
            band.bandwidth = 1.1
            band.gain = 0
            band.bypass = false
        }
        engine.prepare()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recoverFromConfigurationChange() }
        }
    }

    private var deck: Deck { decks[active] }

    // MARK: Loading

    /// Replaces whatever is playing with [source], starting at [seconds].
    func load(_ source: Source, song: Song? = nil, at seconds: Double = 0, gain: Float = 1) throws {
        stopAll()
        if let remote {
            isFallback = false
            remote.load(source, song: song, at: seconds)
            return
        }
        switch source {
        case .file(let url):
            isFallback = false
            let file = try AVAudioFile(forReading: url)
            try startEngine()
            schedule(on: deck, file: file, from: seconds, gain: gain, replacing: true)
        case .stream(let url):
            isFallback = true
            fallbackGain = gain
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 30
            fallback.replaceCurrentItem(with: item)
            fallback.volume = masterVolume * userVolume * gain
            if seconds > 0 { fallback.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
            fallbackEnd = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                                 queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isPlaying = false
                    self?.onEnded?()
                }
            }
            fallbackStatus = item.observe(\.status) { [weak self] item, _ in
                guard item.status == .failed else { return }
                let error = item.error ?? InnerTubeError.noStream
                Task { @MainActor in self?.onFailed?(error) }
            }
        }
    }

    private func schedule(on deck: Deck, file: AVAudioFile, from seconds: Double, gain: Float, replacing: Bool) {
        let rate = file.processingFormat.sampleRate
        let start = min(max(AVAudioFramePosition(seconds * rate), 0), max(file.length - 1, 0))
        if replacing {
            deck.pausedPosition = nil
            deck.lastPosition = Double(start) / rate
            deck.token += 1
            deck.node.stop()
            deck.segments = []
            if deck.format != file.processingFormat {
                engine.disconnectNodeOutput(deck.node)
                engine.connect(deck.node, to: deck.mixer, format: file.processingFormat)
                deck.format = file.processingFormat
            }
            deck.mixer.outputVolume = gain
            resetMix(deck)
            deck.vocals.stop()
            if let stems = deck.stems {
                if deck.vocalFormat != stems.vocals.processingFormat {
                    engine.disconnectNodeOutput(deck.vocals)
                    engine.connect(deck.vocals, to: deck.mixer, format: stems.vocals.processingFormat)
                    deck.vocalFormat = stems.vocals.processingFormat
                }
                let vocalStart = min(max(AVAudioFramePosition(seconds * stems.vocals.processingFormat.sampleRate), 0),
                                     max(stems.vocals.length - 1, 0))
                deck.vocals.scheduleSegment(stems.vocals, startingFrame: vocalStart,
                                            frameCount: AVAudioFrameCount(stems.vocals.length - vocalStart), at: nil)
            }
        }
        let nodeStart = deck.segments.last.map { $0.nodeStart + $0.frameCount } ?? 0
        let segment = Deck.Segment(file: file, startFrame: start, frameCount: file.length - start,
                                   nodeStart: nodeStart, gain: gain)
        deck.segments.append(segment)
        let token = deck.token
        deck.node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start),
                                  at: nil, completionCallbackType: .dataPlayedBack) { [weak self, weak deck] _ in
            Task { @MainActor in
                guard let self, let deck, deck.token == token else { return }
                self.segmentFinished(on: deck)
            }
        }
    }

    private func segmentFinished(on deck: Deck) {
        guard deck === self.deck, !deck.segments.isEmpty else { return }
        deck.segments.removeFirst()
        deck.stems = nil
        if let next = deck.segments.first {
            // Gapless handoff: the queued file is already sounding.
            deck.lastPosition = Double(next.startFrame) / next.file.processingFormat.sampleRate
            deck.mixer.outputVolume = next.gain
            onAdvanced?()
        } else {
            isPlaying = false
            deck.node.stop()
            onEnded?()
        }
        onStateChange?()
    }

    /// Queues [url] right behind the current track on the same deck, for a
    /// gapless join. Falls back to false when the formats differ.
    @discardableResult
    func queueGapless(_ url: URL, gain: Float) -> Bool {
        guard !isFallback, deck.stems == nil, let current = deck.current, deck.segments.count == 1,
              let file = try? AVAudioFile(forReading: url),
              file.processingFormat == current.file.processingFormat else { return false }
        schedule(on: deck, file: file, from: 0, gain: gain, replacing: false)
        return true
    }

    var hasQueuedNext: Bool { deck.segments.count > 1 }

    /// Drops a gapless join that was queued (the queue changed under it).
    func cancelQueuedNext() {
        guard deck.segments.count > 1, let position else { return }
        let playing = isPlaying
        let current = deck.segments[0]
        schedule(on: deck, file: current.file, from: position, gain: current.gain, replacing: true)
        if playing { deck.node.play() }
    }

    /// Starts [url] on the other deck at [startSeconds] and fades across over [seconds].
    func crossfade(to url: URL, startSeconds: Double, gain: Float, over seconds: Double) throws {
        guard canMix else { throw InnerTubeError.noStream }
        let file = try AVAudioFile(forReading: url)
        let outgoing = deck
        let incoming = decks[1 - active]
        fadeTask?.cancel()
        schedule(on: incoming, file: file, from: startSeconds, gain: gain, replacing: true)
        incoming.mixer.outputVolume = 0
        // The outgoing deck's own end no longer matters.
        outgoing.token += 1
        let outgoingGain = outgoing.current?.gain ?? 1
        active = 1 - active
        incoming.node.play()
        isPlaying = true
        onAdvanced?()
        onStateChange?()
        fadeTask = Task { [weak self] in
            let steps = max(Int(seconds * 30), 1)
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                guard self != nil, !Task.isCancelled else { return }
                let t = Double(step) / Double(steps)
                outgoing.mixer.outputVolume = outgoingGain * Float(cos(t * .pi / 2))
                incoming.mixer.outputVolume = gain * Float(sin(t * .pi / 2))
            }
            self?.retire(outgoing)
            self?.fadeTask = nil
        }
    }

    private func retire(_ deck: Deck) {
        deck.node.stop()
        deck.vocals.stop()
        deck.stems = nil
        deck.segments = []
        resetMix(deck)
    }

    private func resetMix(_ deck: Deck) {
        deck.tempo.rate = 1
        deck.tempo.bypass = true
        deck.bass.bands[0].gain = 0
    }

    // MARK: Beat-matched mixes

    /// Seconds before `BeatMix.outStart` at which [mix] should be called.
    static let mixLead = 0.6

    /// Starts [url] on the other deck so its beats land on the current song's:
    /// both keep time through the blend, the bass changes hands halfway, and the
    /// new song then eases back to its own speed. False when it's too late to start.
    func mix(to url: URL, plan: BeatMix, gain: Float) throws -> Bool {
        let outgoing = deck
        guard canMix, isPlaying, rate == 1, outgoing.stems == nil, outgoing.tempo.rate == 1, fadeTask == nil,
              let current = outgoing.current,
              let now = outgoing.node.lastRenderTime, now.isHostTimeValid,
              let played = outgoing.node.playerTime(forNodeTime: now) else { return false }
        let at = Double(played.sampleTime - current.nodeStart + current.startFrame) / current.file.processingFormat.sampleRate
        let incoming = decks[1 - active]
        let file = try AVAudioFile(forReading: url)
        // Changing speed costs a little delay; allow for it so the beats meet at the speaker.
        let stretch = abs(plan.rate - 1) > 0.0005
        let wait = plan.outStart - at + (outgoing.tempo.bypass ? 0 : outgoing.tempo.latency) - (stretch ? incoming.tempo.latency : 0)
        guard wait > 0.05, wait < 2 else { return false }

        schedule(on: incoming, file: file, from: plan.inStart, gain: gain, replacing: true)
        incoming.mixer.outputVolume = 0
        incoming.bass.bands[0].gain = -24
        if stretch {
            incoming.tempo.bypass = false
            incoming.tempo.rate = Float(plan.rate)
        }
        // The player counts the wait on its own clock, which runs at the new speed.
        incoming.node.play(at: AVAudioTime(hostTime: now.hostTime + AVAudioTime.hostTime(forSeconds: wait * plan.rate)))
        outgoing.token += 1
        let outgoingGain = current.gain
        active = 1 - active
        onAdvanced?()
        onStateChange?()

        fadeTask = Task { [weak self] in
            var elapsed = -wait
            var last = ContinuousClock.now
            let settle = plan.beat * 16
            while true {
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                if self.isPlaying { elapsed += (now - last) / .seconds(1) }
                last = now
                let t = min(max(elapsed / plan.seconds, 0), 1)
                outgoing.mixer.outputVolume = outgoingGain * Float(cos(t * .pi / 2))
                incoming.mixer.outputVolume = gain * Float(sin(t * .pi / 2))
                // The bass swaps over one beat in the middle.
                let swap = Float(min(max((elapsed - plan.seconds / 2) / plan.beat + 0.5, 0), 1))
                outgoing.bass.bands[0].gain = -24 * swap
                incoming.bass.bands[0].gain = -24 * (1 - swap)
                guard elapsed >= plan.seconds else { continue }
                if outgoing.current != nil { self.retire(outgoing) }
                let eased = min((elapsed - plan.seconds) / settle, 1)
                incoming.tempo.rate = Float(plan.rate + (1 - plan.rate) * eased)
                if eased >= 1 || !stretch { break }
            }
            self?.fadeTask = nil
        }
        return true
    }

    var isCrossfading: Bool { fadeTask != nil && decks[1 - active].current != nil }

    // MARK: Transport

    func play() {
        if let remote {
            remote.play()
        } else if isFallback {
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            fallback.playImmediately(atRate: rate)
        } else {
            guard deck.current != nil else { return }
            try? startEngine()
            if deck.needsReschedule, let paused = deck.pausedPosition, let current = deck.current {
                // Rescheduled after the engine was torn down (route change).
                schedule(on: deck, file: current.file, from: paused, gain: current.gain, replacing: true)
            }
            if deck.stems != nil, !deck.needsReschedule, let current = deck.current {
                // Two nodes resumed one after the other can land a render apart;
                // start them again together instead.
                schedule(on: deck, file: current.file, from: deck.pausedPosition ?? position ?? 0,
                         gain: current.gain, replacing: true)
            }
            deck.needsReschedule = false
            deck.pausedPosition = nil
            start(deck)
            if decks[1 - active].node.isPlaying == false, decks[1 - active].current != nil { decks[1 - active].node.play() }
        }
        isPlaying = true
        onStateChange?()
    }

    func pause() {
        if let remote {
            remote.pause()
        } else if isFallback {
            fallback.pause()
        } else {
            deck.pausedPosition = position
            for deck in decks {
                deck.node.pause()
                deck.vocals.pause()
            }
        }
        isPlaying = false
        onStateChange?()
    }

    func seek(to seconds: Double) {
        if let remote { return remote.seek(to: seconds) }
        if isFallback {
            fallback.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        finishFadeNow()
        guard let current = deck.current else { return }
        schedule(on: deck, file: current.file, from: seconds, gain: current.gain, replacing: true)
        if isPlaying { start(deck) } else { deck.pausedPosition = seconds }
    }

    func stopAll() {
        remote?.stop()
        fadeTask?.cancel()
        fadeTask = nil
        for deck in decks {
            deck.token += 1
            deck.node.stop()
            deck.vocals.stop()
            deck.stems = nil
            deck.segments = []
            deck.pausedPosition = nil
            deck.needsReschedule = false
            resetMix(deck)
        }
        if let fallbackEnd { NotificationCenter.default.removeObserver(fallbackEnd) }
        fallbackEnd = nil
        fallbackStatus = nil
        fallback.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    private func finishFadeNow() {
        guard fadeTask != nil else { return }
        fadeTask?.cancel()
        fadeTask = nil
        retire(decks[1 - active])
        resetMix(deck)
        if let gain = deck.current?.gain { deck.mixer.outputVolume = gain }
    }

    /// Starts a deck, with its vocal stem on the same render tick.
    private func start(_ deck: Deck) {
        guard deck.stems != nil else {
            deck.node.play()
            return
        }
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        deck.node.play(at: when)
        deck.vocals.play(at: when)
    }

    // MARK: Sing mode

    /// The file the current track plays from, when it is one.
    var currentFileURL: URL? {
        guard canMix, let current = deck.current else { return nil }
        return deck.stems?.original.url ?? current.file.url
    }

    var hasStems: Bool { deck.stems != nil }

    /// Plays the current track as its instrumental with the vocals on their
    /// own node at [vocalGain], from where it is now.
    func useStems(instrumental: URL, vocals: URL, vocalGain: Float) throws {
        guard canMix, let current = deck.current, !isCrossfading else { throw InnerTubeError.noStream }
        let inst = try AVAudioFile(forReading: instrumental)
        let voice = try AVAudioFile(forReading: vocals)
        let at = position ?? 0
        if deck.segments.count > 1 { deck.segments.removeLast(deck.segments.count - 1) }
        deck.stems = (voice, deck.stems?.original ?? current.file)
        deck.vocals.volume = vocalGain
        schedule(on: deck, file: inst, from: at, gain: current.gain, replacing: true)
        if isPlaying { start(deck) } else { deck.pausedPosition = at }
    }

    /// Back to the original recording, from where it is now.
    func dropStems() {
        guard let stems = deck.stems, let current = deck.current else { return }
        let at = position ?? 0
        deck.stems = nil
        schedule(on: deck, file: stems.original, from: at, gain: current.gain, replacing: true)
        if isPlaying { start(deck) } else { deck.pausedPosition = at }
    }

    var vocalGain: Float {
        get { deck.vocals.volume }
        set { for deck in decks { deck.vocals.volume = newValue } }
    }

    private func startEngine() throws {
        if !engine.isRunning {
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            try engine.start()
        }
    }

    // MARK: Position

    /// Seconds into the current track.
    var position: Double? {
        if let remote { return remote.position }
        if isFallback {
            let seconds = fallback.currentTime().seconds
            return seconds.isFinite ? seconds : nil
        }
        guard let current = deck.current else { return nil }
        if let paused = deck.pausedPosition { return paused }
        let rate = current.file.processingFormat.sampleRate
        guard let nodeTime = deck.node.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = deck.node.playerTime(forNodeTime: nodeTime) else {
            return deck.lastPosition
        }
        let frame = playerTime.sampleTime - current.nodeStart + current.startFrame
        deck.lastPosition = min(max(Double(frame) / rate, 0), Double(current.file.length) / rate)
        return deck.lastPosition
    }

    /// The current file's real length (fragmented m4a reports it right here, unlike AVPlayer).
    var duration: Double? {
        if let remote { return remote.duration }
        if isFallback {
            let seconds = fallback.currentItem?.duration.seconds ?? .nan
            return seconds.isFinite && seconds > 0 ? seconds : nil
        }
        guard let file = deck.current?.file else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    // MARK: Effects

    func setLoudnessGain(_ gain: Float) {
        if isFallback {
            fallbackGain = gain
            fallback.volume = masterVolume * userVolume * gain
        } else if fadeTask == nil {
            deck.mixer.outputVolume = gain
            if !deck.segments.isEmpty { deck.segments[0].gain = gain }
        }
    }

    func applyEqualizer(enabled: Bool, bands: [Double], preamp: Double, balance: Double) {
        eq.bypass = !enabled
        for (index, band) in eq.bands.enumerated() {
            band.gain = Float(index < bands.count ? bands[index] : 0)
        }
        eq.globalGain = enabled ? Float(preamp) : 0
        bus.pan = Float(max(-1, min(1, balance)))
    }

    // MARK: Network speakers

    /// Plays through [output] from the next load on; nil comes back to this device.
    func setRemote(_ output: RemoteOutput?) {
        stopAll()
        if let remote {
            (remote.onChange, remote.onEnded, remote.onFailed, remote.onLost) = (nil, nil, nil, nil)
            remote.disconnect()
        }
        remote = output
        isPlaying = false
        output?.onChange = { [weak self] in
            guard let self, let remote = self.remote else { return }
            self.isPlaying = remote.isPlaying
            self.onStateChange?()
        }
        output?.onEnded = { [weak self] in
            self?.isPlaying = false
            self?.onEnded?()
        }
        output?.onFailed = { [weak self] in self?.onFailed?($0) }
    }

    // MARK: Route changes

    /// A route or format change stops the engine; pick up where we were.
    private func recoverFromConfigurationChange() {
        guard canMix, let current = deck.current else { return }
        let position = self.position ?? 0
        let wasPlaying = isPlaying
        finishFadeNow()
        deck.format = nil
        deck.vocalFormat = nil
        schedule(on: deck, file: current.file, from: position, gain: current.gain, replacing: true)
        if wasPlaying {
            try? startEngine()
            start(deck)
        } else {
            deck.pausedPosition = position
            deck.needsReschedule = true
        }
    }

    #if os(macOS)
    /// Sends the sound to one Core Audio device, carrying on from the same place.
    func setOutput(device: AudioDeviceID, uid: String) {
        fallback.audioOutputDeviceUniqueID = uid
        guard let unit = engine.outputNode.audioUnit else { return }
        var device = device
        var now = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &now, &size)
        guard now != device else { return }
        _ = position  // Notes where we are before the engine stops.
        engine.stop()
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, size)
        if status != noErr { playbackLog.error("output device refused: \(status)") }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        recoverFromConfigurationChange()
    }
    #endif

    // MARK: Analysis

    /// Where the sound starts and ends in [url] (above about -45 dBFS),
    /// read from the first and last 25 seconds. Used by AutoMix and
    /// "Skip silence".
    nonisolated static func audibleBounds(of url: URL) -> (start: Double, end: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let window = AVAudioFrameCount(rate * 0.05)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: window) else { return nil }
        let threshold: Float = 0.0056  // -45 dBFS
        let total = Double(file.length) / rate

        func loud(at frame: AVAudioFramePosition) -> Bool {
            file.framePosition = frame
            guard (try? file.read(into: buffer, frameCount: window)) != nil, let data = buffer.floatChannelData else { return false }
            var sum: Float = 0
            let channels = Int(buffer.format.channelCount)
            let count = Int(buffer.frameLength)
            guard count > 0 else { return false }
            for c in 0..<channels { for i in 0..<count { sum += data[c][i] * data[c][i] } }
            return (sum / Float(count * channels)).squareRoot() > threshold
        }

        let step = AVAudioFramePosition(window)
        let headLimit = min(file.length, AVAudioFramePosition(rate * 25))
        var start: AVAudioFramePosition = 0
        var frame: AVAudioFramePosition = 0
        while frame < headLimit {
            if loud(at: frame) { start = frame; break }
            frame += step
        }
        var end = file.length
        frame = file.length - step
        let tailLimit = max(0, file.length - AVAudioFramePosition(rate * 25))
        while frame > tailLimit {
            if loud(at: frame) { end = frame + step; break }
            frame -= step
        }
        let startSeconds = Double(start) / rate
        let endSeconds = min(Double(end) / rate, total)
        guard endSeconds > startSeconds + 5 else { return nil }
        return (startSeconds, endSeconds)
    }
}
