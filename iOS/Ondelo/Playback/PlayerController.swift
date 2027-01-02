import AVFoundation
import Foundation
import MediaPlayer
import Network
import Observation
#if canImport(UIKit)
import UIKit
#endif
import os

let playbackLog = Logger(subsystem: "com.music.gamadev09.ondelo", category: "playback")

struct QueueItem: Identifiable, Hashable {
    enum Tier { case user, context, autoplay }
    let id = UUID()
    var song: Song
    var tier: Tier = .context
}

enum RepeatMode: CaseIterable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// The player: the audio engine, a queue, and everything around it — the iOS
/// counterpart of Android's `PlaybackService` + `QueueCoordinator`.
@Observable
@MainActor
final class PlayerController {
    static let shared = PlayerController()

    // MARK: Observable state

    private(set) var queue: [QueueItem] = []
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String?
    private(set) var lyrics: Lyrics?
    private(set) var lyricsLoading = false
    /// Translated or romanized text by line id, for the current display mode.
    private(set) var lyricsRomanization: [Int: String] = [:]
    private(set) var lyricsTranslation: [Int: String] = [:]
    private(set) var lyricsOverlayLoading = false
    private(set) var lyricsOverlayNote: String?
    private(set) var stream: ResolvedStream?
    /// What's really playing, read from its file (nil while it streams).
    private(set) var audioFormat: AudioFormatInfo?
    /// Colours from the current artwork (Now Playing tint, widget, background).
    private(set) var palette: ArtworkPalette = .fallback
    private(set) var queueSource: String?
    var shuffleEnabled = false {
        didSet {
            if shuffleEnabled != oldValue {
                if shuffleEnabled && repeatMode == .one {
                    repeatMode = .off
                }
                applyShuffle()
            }
        }
    }
    var repeatMode: RepeatMode = .off {
        didSet {
            if repeatMode == .one && shuffleEnabled {
                shuffleEnabled = false
            }
            queueChanged()
        }
    }
    var playbackSpeed: Float = 1.0 { didSet { engine.rate = playbackSpeed } }
    /// The app's own volume, 0–1 (Mac only; the iPhone uses its buttons).
    var volume: Double = UserDefaults.standard.object(forKey: "playerVolume") as? Double ?? 1 {
        didSet {
            engine.userVolume = Self.gain(forVolume: volume)
            UserDefaults.standard.set(volume, forKey: "playerVolume")
        }
    }

    #if DEBUG
    /// Silences test runs without changing the saved volume.
    func muteForTesting() { engine.userVolume = 0 }
    #endif

    /// Loudness follows the cube of the slider, so its middle sounds like half.
    private static func gain(forVolume volume: Double) -> Float { Float(pow(min(max(volume, 0), 1), 3)) }
    private(set) var sleepTimerEnd: Date?
    private(set) var sleepAfterCurrentSong = false
    var isScrubbing = false

    var current: QueueItem? { queue.indices.contains(currentIndex) ? queue[currentIndex] : nil }
    var currentSong: Song? { current?.song }
    var upNext: ArraySlice<QueueItem> { queue.indices.contains(currentIndex) ? queue[(currentIndex + 1)...] : [] }
    var hasNext: Bool { currentIndex + 1 < queue.count || repeatMode == .all }

    // MARK: Internals

    private let engine = AudioEngine()
    private var ticker: Timer?
    /// The next track, fetched to disk and ready for a gapless join or crossfade.
    private var preparedNext: PreparedTrack?
    private var prepareTask: Task<Void, Never>?
    private var preparingId: UUID?
    /// Audible start and end of the current file (AutoMix, Skip silence).
    private var currentBounds: (start: Double, end: Double)?
    private var currentRhythm: TrackRhythm?
    private var handingOff = false
    /// A seek made while the track was still loading.
    private var pendingSeek: Double?
    private var loadTask: Task<Void, Never>?
    /// Finding the current song's lossless or Atmos copy.
    private var upgradeTask: Task<Void, Never>?
    /// Songs whose better copy wouldn't play.
    private var refusedCopies: Set<String> = []
    private var autoplayTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var unshuffledOrder: [UUID] = []
    private var retriedCurrent = false
    private var artworkCache: (String, MPMediaItemArtwork)?
    private let pathMonitor = NWPathMonitor()
    private var onCellular = false

    private let streamCache: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("stream", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        configureAudioSession()
        configureRemoteCommands()
        engine.onStateChange = { [weak self] in
            guard let self else { return }
            self.isPlaying = self.engine.isPlaying
            if self.isPlaying, let song = self.currentSong {
                let videoId = song.videoId
                Task { await PlaybackTracker.shared.onPlaying(videoId: videoId) }
            }
            if let level = self.engine.remote?.volume { self.remoteVolume = level }
            self.updateNowPlaying()
        }
        engine.onEnded = { [weak self] in self?.trackEnded() }
        engine.onAdvanced = { [weak self] in self?.didAdvance() }
        engine.onFailed = { [weak self] error in self?.handleItemFailure(error) }
        applyEqualizer()
        engine.userVolume = Self.gain(forVolume: volume)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.usesInterfaceType(.cellular)
            Task { @MainActor in self?.onCellular = cellular }
        }
        pathMonitor.start(queue: DispatchQueue(label: "sonora.path"))
    }

    // MARK: Queue entry points

    /// Replaces the queue with [songs] and starts at [index].
    func play(_ songs: [Song], startAt index: Int = 0, source: String? = nil, shuffle: Bool = false) {
        guard !songs.isEmpty else { return }
        queue = songs.map { QueueItem(song: $0) }
        queueSource = source
        unshuffledOrder = queue.map(\.id)
        currentIndex = min(max(index, 0), queue.count - 1)
        if shuffle {
            shuffleEnabled = true
            let first = queue[currentIndex]
            var rest = queue
            rest.remove(at: currentIndex)
            queue = [first] + rest.shuffled()
            currentIndex = 0
        } else if shuffleEnabled {
            applyShuffle()
        }
        loadCurrent(autoplay: true)
    }

    /// Plays [song] followed by its radio queue.
    func startRadio(_ song: Song) {
        play([song], source: "\(song.title) Radio")
        Task {
            guard let radio = try? await MusicRepository.radio(for: song) else { return }
            guard currentSong?.videoId == song.videoId else { return }
            let extra = radio.dropFirst().map { QueueItem(song: $0, tier: .autoplay) }
            queue.append(contentsOf: extra)
            unshuffledOrder.append(contentsOf: extra.map(\.id))
            queueChanged()
        }
    }

    func playWatchTarget(_ target: WatchTarget, source: String) {
        Task {
            do {
                let songs = try await MusicRepository.watchPlaylist(target)
                play(songs, source: source)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func playNext(_ songs: [Song]) {
        guard !queue.isEmpty else { return play(songs) }
        let items = songs.map { QueueItem(song: $0, tier: .user) }
        queue.insert(contentsOf: items, at: min(currentIndex + 1, queue.count))
        unshuffledOrder.append(contentsOf: items.map(\.id))
        queueChanged()
    }

    func addToQueue(_ songs: [Song]) {
        guard !queue.isEmpty else { return play(songs) }
        let items = songs.map { QueueItem(song: $0, tier: .user) }
        // Ahead of autoplay suggestions, which are only filler.
        let insertAt = queue.indices.dropFirst(currentIndex + 1).first { queue[$0].tier == .autoplay } ?? queue.count
        queue.insert(contentsOf: items, at: insertAt)
        unshuffledOrder.append(contentsOf: items.map(\.id))
        queueChanged()
    }

    func jump(to item: QueueItem) {
        guard let index = queue.firstIndex(of: item) else { return }
        currentIndex = index
        loadCurrent(autoplay: true)
    }

    func removeFromQueue(_ item: QueueItem) {
        guard let index = queue.firstIndex(of: item), index != currentIndex else { return }
        queue.remove(at: index)
        if index < currentIndex { currentIndex -= 1 }
        unshuffledOrder.removeAll { $0 == item.id }
        queueChanged()
    }

    /// Moves within Up Next (offsets relative to the item after the current one).
    func moveUpNext(from source: IndexSet, to destination: Int) {
        let base = currentIndex + 1
        var upcoming = Array(queue[base...])
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue.replaceSubrange(base..., with: upcoming)
        queueChanged()
    }

    func clearUpNext() {
        guard queue.indices.contains(currentIndex) else { return }
        queue.removeSubrange((currentIndex + 1)...)
        queueChanged()
    }

    private func applyShuffle() {
        guard let current else { return }
        if shuffleEnabled {
            unshuffledOrder = queue.map(\.id)
            let upcoming = queue[(currentIndex + 1)...].shuffled()
            queue = Array(queue[...currentIndex]) + upcoming
        } else {
            let lookup = Dictionary(uniqueKeysWithValues: queue.map { ($0.id, $0) })
            var restored = unshuffledOrder.compactMap { lookup[$0] }
            let known = Set(unshuffledOrder)
            restored += queue.filter { !known.contains($0.id) }
            queue = restored
            currentIndex = queue.firstIndex(of: current) ?? 0
        }
        queueChanged()
    }

    // MARK: Transport

    func togglePlayPause() { isPlaying ? pause() : resume() }

    /// For Siri: iOS may stop an app it woke in the background as soon as the answer is given, unless music is playing.
    func waitUntilPlaying() async {
        for _ in 0..<60 where engine.isPlaying == false && errorMessage == nil { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func pause() {
        engine.pause()
        ListenTogether.shared.localPlayPause(false, positionMs: Int(currentTime * 1000))
    }

    func resume() {
        if engine.position == nil, current != nil {
            loadCurrent(autoplay: true, at: currentTime)
        } else {
            engine.play()
        }
        ListenTogether.shared.localPlayPause(true, positionMs: Int(currentTime * 1000))
    }

    /// Follows a Listen Together party onto [song].
    func playFromParty(_ song: Song, at seconds: Double, playing: Bool) {
        queue = [QueueItem(song: song)]
        unshuffledOrder = queue.map(\.id)
        currentIndex = 0
        queueSource = "Listen Together"
        loadCurrent(autoplay: playing, at: seconds)
    }

    func next() {
        guard !queue.isEmpty else { return }
        if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            return
        }
        loadCurrent(autoplay: true)
    }

    func previous() {
        if currentTime > 3 || currentIndex == 0 {
            seek(to: 0)
            return
        }
        currentIndex -= 1
        loadCurrent(autoplay: true)
    }

    func seek(to seconds: Double) {
        currentTime = seconds
        handingOff = false
        if engine.hasQueuedNext { engine.cancelQueuedNext() }
        if engine.position == nil { pendingSeek = seconds }
        engine.seek(to: seconds)
        updateNowPlaying()
        ListenTogether.shared.localSeek(Int(seconds * 1000))
    }

    func dismissError() { errorMessage = nil }

    // MARK: Network speakers

    /// The network speaker playing now, if any.
    private(set) var remoteName: String?
    private var remoteVolume: Double?

    /// The level the volume slider shows and sets: the network speaker's own while one is connected.
    var outputVolume: Double {
        get { remoteName == nil ? volume : remoteVolume ?? 0 }
        set {
            guard remoteName != nil else { volume = newValue; return }
            // Until it reports its level there's nothing sensible to change it from.
            guard remoteVolume != nil else { return }
            remoteVolume = newValue
            engine.remote?.setVolume(newValue)
        }
    }

    /// Moves playback to [output], or back to this device, from the same place in the song.
    func setRemote(_ output: RemoteOutput?) {
        let at = currentTime
        let wasPlaying = isPlaying
        engine.setRemote(output)
        isPlaying = false
        remoteName = output?.name
        remoteVolume = output?.volume ?? (output != nil ? 0.5 : nil)
        output?.onLost = { [weak self] in
            guard let self else { return }
            let name = self.remoteName ?? ""
            let at = self.currentTime
            self.engine.setRemote(nil)
            self.isPlaying = false
            self.remoteName = nil
            OutputManager.shared.onRemoteLost()
            if self.current != nil { self.loadCurrent(autoplay: false, at: at, fresh: false) }
            self.errorMessage = "\(name) disconnected."
        }
        if current != nil { loadCurrent(autoplay: wasPlaying, at: at, fresh: false) }
    }

    // MARK: Loading

    /// Resets per-track state for [song] becoming current.
    private func beginTrack(_ song: Song) {
        let previousPosition = Int(currentTime)
        Task { await PlaybackTracker.shared.onTrackChanged(positionSeconds: previousPosition) }
        VocalSeparator.shared.trackChanged(song.videoId)
        ArtworkVideoCenter.shared.load(songId: song.videoId, title: song.title, artist: song.artist,
                                       album: song.albumName) { [weak self] in self?.updateNowPlaying() }
        pendingSeek = nil
        errorMessage = nil
        retriedCurrent = false
        currentTime = 0
        duration = song.durationSeconds ?? 0
        currentBounds = nil
        currentRhythm = nil
        handingOff = false
        playingFile = nil
        loadLyrics(for: song)
        LibraryStore.shared.recordPlay(song)
        Scrobbler.shared.trackStarted(song)
        ListenTogether.shared.localTrackChanged(song)
        updateNowPlaying()
    }

    /// [fresh] is false when the same song only moves to another output.
    private func loadCurrent(autoplay: Bool, at start: Double = 0, fresh: Bool = true) {
        loadTask?.cancel()
        prepareTask?.cancel()
        upgradeTask?.cancel()
        preparedNext = nil
        guard let item = current else { return }
        let song = item.song
        if fresh { beginTrack(song) }
        stream = nil
        audioFormat = nil
        engine.stopAll()
        isBuffering = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await self.prepare(song)
                guard !Task.isCancelled, self.current?.id == item.id else { return }
                self.stream = prepared.stream
                self.audioFormat = prepared.format
                try self.engine.load(prepared.source, song: song, at: start, gain: prepared.gain)
                self.playingFile = prepared.fileURL
                self.syncLyricsIfReady()
                if let d = self.engine.duration { self.duration = d }
                playbackLog.info("loaded \(song.videoId, privacy: .public) as \(self.engine.isFallback ? "HLS fallback" : "file", privacy: .public), \(Int(self.duration))s")
                self.isBuffering = false
                self.currentBounds = prepared.bounds
                self.currentRhythm = prepared.rhythm
                if let pending = self.pendingSeek {
                    self.engine.seek(to: pending)
                } else if start == 0, AppSettings.shared.skipSilence, let lead = prepared.bounds?.start, lead > 0.5 {
                    self.engine.seek(to: lead)
                }
                self.pendingSeek = nil
                if autoplay { self.engine.play() }
                self.updateNowPlaying()
                self.upgradeCurrent()
                self.prefetchNext()
                self.extendWithAutoplayIfNeeded()
            } catch is CancellationError {
            } catch {
                guard self.current?.id == item.id else { return }
                // A damaged cache file: drop it and fetch again once.
                if !self.retriedCurrent, self.dropBetterCopy(of: song) {
                    self.retriedCurrent = true
                    self.loadCurrent(autoplay: autoplay, at: start)
                    return
                }
                let cached = self.cacheFile(for: song)
                if !self.retriedCurrent, FileManager.default.fileExists(atPath: cached.path) {
                    self.retriedCurrent = true
                    try? FileManager.default.removeItem(at: cached)
                    self.loadCurrent(autoplay: autoplay, at: start)
                    return
                }
                self.fail(error)
            }
        }
    }

    struct PreparedTrack {
        var itemId: UUID
        var source: AudioEngine.Source
        var gain: Float
        var stream: ResolvedStream?
        var bounds: (start: Double, end: Double)?
        var rhythm: TrackRhythm?
        var format: AudioFormatInfo?

        var fileURL: URL? {
            if case .file(let url) = source { return url }
            return nil
        }
    }

    // MARK: Sing mode

    /// The file the current track plays from (nil while it streams).
    var currentFileURL: URL? { engine.currentFileURL }

    /// Plays the current track as stems; false when it isn't playing from a file.
    func useStems(instrumental: URL, vocals: URL, vocalGain: Float) -> Bool {
        do {
            try engine.useStems(instrumental: instrumental, vocals: vocals, vocalGain: vocalGain)
            return true
        } catch {
            playbackLog.error("stems: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func dropStems() { engine.dropStems() }

    func setVocalGain(_ gain: Float) { engine.vocalGain = gain }

    func cacheFile(for song: Song) -> URL {
        streamCache.appendingPathComponent("\(song.videoId.replacingOccurrences(of: "/", with: "_")).m4a")
    }

    /// Gets [song] onto disk when it can (download, cache, other sources, or
    /// a fast parallel fetch), else an HLS stream for the fallback player.
    private func prepare(_ song: Song, itemId: UUID? = nil) async throws -> PreparedTrack {
        let id = itemId ?? current?.id ?? UUID()
        var prepared: PreparedTrack
        var local: URL?
        if let file = DownloadManager.shared.fileURL(for: song) {
            prepared = PreparedTrack(itemId: id, source: .file(file), gain: 1)
            local = file
        } else if !song.isYouTube {
            let url = try await SourceRegistry.fileURL(for: song, cache: cacheFile(for: song))
            prepared = PreparedTrack(itemId: id, source: .file(url), gain: 1)
            local = url
        } else {
            if AppSettings.shared.offlineMode { throw InnerTubeError.unplayable("Offline mode: this song isn't downloaded.") }
            let cached = cacheFile(for: song)
            let quality = onCellular ? AppSettings.shared.streamQualityCellular : AppSettings.shared.streamQualityWifi
            // The next song has time to wait for its better copy; the current one starts now
            // and changes over when it arrives (see upgradeCurrent).
            var better = savedBetterCopy(of: song)
            if better == nil, itemId != nil { better = await fetchBetterCopy(of: song, within: 45) }
            try Task.checkCancellation()
            if let better {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: better.path)
                let known = try? await StreamResolver.shared.directStream(for: song.videoId, quality: quality)
                prepared = PreparedTrack(itemId: id, source: .file(better),
                                         gain: AddonStreams.isAtmosFile(better) ? 1 : loudnessGain(known?.loudnessDb))
            } else if FileManager.default.fileExists(atPath: cached.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
                let known = await StreamResolver.shared.cached(song.videoId, quality: quality)
                prepared = PreparedTrack(itemId: id, source: .file(cached), gain: loudnessGain(known?.loudnessDb), stream: known)
            } else if AppSettings.shared.preferHigherQuality, quality != .low,
                      let twin = await SourceRegistry.higherQualityTwin(of: song, cache: cached) {
                trimStreamCache()
                prepared = PreparedTrack(itemId: id, source: .file(twin), gain: 1)
            } else {
                do {
                    let resolved = try await StreamResolver.shared.directStream(for: song.videoId, quality: quality)
                    let partial = cached.appendingPathExtension("part")
                    try await ChunkedFetcher.download(resolved, to: partial) { _ in }
                    try? FileManager.default.removeItem(at: cached)
                    try FileManager.default.moveItem(at: partial, to: cached)
                    trimStreamCache()
                    prepared = PreparedTrack(itemId: id, source: .file(cached), gain: loudnessGain(resolved.loudnessDb),
                                             stream: resolved)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // No direct file today: stream HLS through the plain player instead.
                    playbackLog.error("direct fetch failed for \(song.videoId, privacy: .public), using HLS: \(error.localizedDescription, privacy: .public)")
                    let resolved = try await StreamResolver.shared.stream(for: song.videoId, quality: quality)
                    prepared = PreparedTrack(itemId: id, source: .stream(resolved.url), gain: loudnessGain(resolved.loudnessDb),
                                             stream: resolved)
                }
            }
        }
        if let file = prepared.fileURL ?? local { await settle(&prepared, file: file) }
        return prepared
    }

    /// Reads what [file] holds, and its edges and beat where the settings need them.
    private func settle(_ prepared: inout PreparedTrack, file: URL) async {
        let format = await Task.detached(priority: .userInitiated) { AudioFormatInfo(file) }.value
        prepared.format = format
        // Only the system player renders Atmos; the mixer would flatten it to plain surround.
        // A network speaker can't take it from there, so it gets the mixer's version.
        if format?.codec == "Dolby Digital Plus", engine.remote == nil { prepared.source = .stream(file) }
        let settings = AppSettings.shared
        if let url = prepared.fileURL, settings.autoMix || settings.skipSilence {
            prepared.bounds = await Task.detached(priority: .utility) { AudioEngine.audibleBounds(of: url) }.value
            if settings.autoMix, let bounds = prepared.bounds {
                prepared.rhythm = await Task.detached(priority: .utility) {
                    BeatAnalyzer.analyze(url, start: bounds.start, end: bounds.end)
                }.value
            }
        }
    }

    // MARK: Lossless and Atmos

    private var wantsBetterCopies: Bool {
        let quality = onCellular ? AppSettings.shared.streamQualityCellular : AppSettings.shared.streamQualityWifi
        return quality == .lossless && Addons.shared.canImprove
    }

    private func betterCacheFile(for song: Song) -> URL {
        streamCache.appendingPathComponent(cacheFile(for: song).deletingPathExtension().lastPathComponent + "-best.m4a")
    }

    private func savedBetterCopy(of song: Song) -> URL? {
        guard wantsBetterCopies, !refusedCopies.contains(song.videoId) else { return nil }
        return AddonStreams.existing(for: betterCacheFile(for: song), atmos: Addons.atmosWelcome)
    }

    /// Forgets a better copy that wouldn't play. False when there was none.
    private func dropBetterCopy(of song: Song) -> Bool {
        guard let file = savedBetterCopy(of: song) else { return false }
        refusedCopies.insert(song.videoId)
        try? FileManager.default.removeItem(at: file)
        return true
    }

    /// The same recording from an addon, fetched whole. Nil when there's none, or it takes too long.
    private func fetchBetterCopy(of song: Song, within seconds: Double) async -> URL? {
        guard wantsBetterCopies, !refusedCopies.contains(song.videoId) else { return nil }
        let cache = betterCacheFile(for: song)
        let file = await withTaskGroup(of: URL?.self) { group in
            group.addTask { @MainActor in
                var length = song.durationSeconds
                if length == nil { length = try? await StreamResolver.shared.directStream(for: song.videoId, quality: .high).durationSeconds }
                guard let length, let answer = try? await Addons.shared.betterCopy(of: song, seconds: length, atmos: Addons.atmosWelcome) else { return nil }
                do {
                    let file = try await AddonStreams.download(answer, cache: cache)
                    // A preview, or a fetch cut short, isn't a better copy.
                    let got = await Task.detached { AudioFormatInfo(file)?.seconds }.value ?? 0
                    guard abs(got - length) <= 5 else {
                        playbackLog.info("better copy of \(song.videoId, privacy: .public) is \(Int(got))s, not \(Int(length))s")
                        self.refusedCopies.insert(song.videoId)
                        try? FileManager.default.removeItem(at: file)
                        return nil
                    }
                    return file
                } catch {
                    playbackLog.info("better copy of \(song.videoId, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if file != nil { trimStreamCache() }
        return file
    }

    /// Finds the playing song's lossless or Atmos copy and changes over to it, at the same place.
    private func upgradeCurrent() {
        upgradeTask?.cancel()
        guard let item = current, item.song.isYouTube, wantsBetterCopies, engine.remote == nil, !AppSettings.shared.offlineMode,
              DownloadManager.shared.fileURL(for: item.song) == nil, savedBetterCopy(of: item.song) == nil else { return }
        let gain = loudnessGain(stream?.loudnessDb)
        upgradeTask = Task { [weak self] in
            guard let self, let file = await self.fetchBetterCopy(of: item.song, within: 120), !Task.isCancelled else { return }
            var prepared = PreparedTrack(itemId: item.id, source: .file(file), gain: AddonStreams.isAtmosFile(file) ? 1 : gain)
            await self.settle(&prepared, file: file)
            // Left for next time when the song is nearly over, being sung over, or already moving on.
            guard !Task.isCancelled, prepared.format != nil, self.current?.id == item.id, !self.handingOff, !self.engine.hasStems,
                  self.engine.remote == nil, let at = self.engine.position, self.duration - at > 15 else { return }
            let playing = self.engine.isPlaying
            do {
                try self.engine.load(prepared.source, song: item.song, at: at, gain: prepared.gain)
            } catch {
                self.refusedCopies.insert(item.song.videoId)
                self.loadCurrent(autoplay: playing, at: at, fresh: false)
                return
            }
            self.stream = nil
            self.audioFormat = prepared.format
            self.currentBounds = prepared.bounds
            self.currentRhythm = prepared.rhythm
            if playing { self.engine.play() }
            self.updateNowPlaying()
            playbackLog.info("changed over to \(prepared.format?.detail ?? "", privacy: .public) at \(Int(at))s")
        }
    }

    /// The streamed fallback failed (expired URL and the like): one fresh try.
    private func handleItemFailure(_ error: Error?) {
        guard let song = currentSong else { return }
        playbackLog.error("item failed for \(song.videoId, privacy: .public): \(String(describing: error), privacy: .public)")
        if !retriedCurrent {
            retriedCurrent = true
            let position = currentTime
            _ = dropBetterCopy(of: song)
            Task {
                await StreamResolver.shared.forget(song.videoId)
                let retried = retriedCurrent
                loadCurrent(autoplay: true, at: position)
                retriedCurrent = retried
            }
        } else {
            fail(error ?? InnerTubeError.noStream)
        }
    }

    private func fail(_ error: Error) {
        playbackLog.error("playback failed for \(self.currentSong?.videoId ?? "-", privacy: .public): \(String(describing: error), privacy: .public)")
        isBuffering = false
        errorMessage = error.localizedDescription
        // Keep the queue moving rather than stalling on one bad track.
        let failedId = current?.id
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if current?.id == failedId, currentIndex + 1 < queue.count { next() }
        }
    }

    private func trackEnded() {
        Scrobbler.shared.trackFinished()
        let finalPos = Int(currentTime)
        Task { await PlaybackTracker.shared.onPlaybackFinished(positionSeconds: finalPos) }
        if sleepAfterCurrentSong {
            sleepAfterCurrentSong = false
            seek(to: 0)
            pause()
            return
        }
        if repeatMode == .one {
            seek(to: 0)
            engine.play()
            if let song = currentSong {
                let videoId = song.videoId
                Task { await PlaybackTracker.shared.onPlaying(videoId: videoId) }
            }
            return
        }
        if currentIndex + 1 < queue.count || repeatMode == .all {
            next()
        } else {
            seek(to: 0)
            pause()
        }
    }

    /// The engine moved on to the prepared track (gapless join or crossfade).
    private func didAdvance() {
        Scrobbler.shared.trackFinished()
        guard let next = preparedNext, let index = queue.firstIndex(where: { $0.id == next.itemId }) else {
            // The queue changed under the join; play what's actually next.
            self.next()
            return
        }
        preparedNext = nil
        playbackLog.info("handoff to \(self.queue[index].song.videoId, privacy: .public) at \(Int(self.currentTime))s of \(Int(self.duration))s")
        currentIndex = index
        beginTrack(queue[index].song)
        stream = next.stream
        audioFormat = next.format
        currentBounds = next.bounds
        currentRhythm = next.rhythm
        if let d = engine.duration { duration = d }
        prefetchNext()
        upgradeCurrent()
        extendWithAutoplayIfNeeded()
    }

    private func tick() {
        guard let position = engine.position else { return }
        if !isScrubbing { currentTime = position }
        if !engine.isFallback, let d = engine.duration, abs(d - duration) > 1 { duration = d }
        if engine.isPlaying {
            planHandoff(at: position)
            if let song = currentSong {
                let videoId = song.videoId
                let seconds = Int(position)
                Task { await PlaybackTracker.shared.onProgress(videoId: videoId, positionSeconds: seconds) }
            }
        }
        Scrobbler.shared.progress(position, duration: duration)
    }

    /// Which queue item plays after the current one, if any.
    private func handoffTarget() -> QueueItem? {
        if sleepAfterCurrentSong { return nil }
        if repeatMode == .one { return current }
        if currentIndex + 1 < queue.count { return queue[currentIndex + 1] }
        if repeatMode == .all { return queue.first }
        return nil
    }

    /// Crossfade, AutoMix, Skip silence or a gapless join, as the settings ask.
    private func planHandoff(at position: Double) {
        guard engine.canMix, !handingOff, duration > 0 else { return }
        guard let next = preparedNext, next.itemId == handoffTarget()?.id, let url = next.fileURL else {
            if engine.hasQueuedNext { engine.cancelQueuedNext() }
            return
        }
        let settings = AppSettings.shared
        let trims = settings.autoMix || settings.skipSilence
        let end = trims ? (currentBounds?.end ?? duration) : duration
        let fade = settings.crossfadeSeconds > 0 ? settings.crossfadeSeconds : (settings.autoMix ? 6 : 0)
        let remaining = end - position
        let startAt = trims ? (next.bounds?.start ?? 0) : 0
        if settings.autoMix, playbackSpeed == 1, !engine.hasStems,
           let plan = BeatMix.plan(out: currentRhythm?.tail, end: end, into: next.rhythm?.head, start: startAt) {
            let lead = plan.outStart - position
            // Too late for it after a seek near the end: fade instead.
            if lead > 0.1 {
                guard lead <= AudioEngine.mixLead else { return }
                handingOff = true
                if (try? engine.mix(to: url, plan: plan, gain: next.gain)) == true {
                    playbackLog.info("beat mix: \(plan.beats) beats at \(Int(60 / plan.beat)) bpm, rate \(plan.rate)")
                    return
                }
                handingOff = false
            }
        }
        if fade > 0 {
            guard remaining <= fade, remaining > 0.2 else { return }
            handingOff = true
            do {
                try engine.crossfade(to: url, startSeconds: startAt, gain: next.gain, over: remaining)
            } catch {
                handingOff = false
            }
        } else if trims, end < duration - 0.3 {
            // Skip the dead air at the end: jump straight to the next song.
            guard remaining <= 0.05 else { return }
            handingOff = true
            do {
                try engine.crossfade(to: url, startSeconds: startAt, gain: next.gain, over: 0.05)
            } catch {
                handingOff = false
            }
        } else if remaining < 8, !engine.hasQueuedNext {
            engine.queueGapless(url, gain: next.gain)
        }
    }

    /// Fetches the next track to disk so the join is instant.
    private func prefetchNext() {
        prepareTask?.cancel()
        preparedNext = nil
        preparingId = nil
        guard let target = handoffTarget() else { return }
        preparingId = target.id
        prepareTask = Task { [weak self] in
            guard let self else { return }
            // Let the current track settle first.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let prepared = try? await self.prepare(target.song, itemId: target.id),
                  !Task.isCancelled, self.handoffTarget()?.id == target.id else { return }
            self.preparedNext = prepared
            playbackLog.info("prepared next \(target.song.videoId, privacy: .public)")
        }
    }

    /// The upcoming track changed: prepare the new one.
    private func queueChanged() {
        guard current != nil, handoffTarget()?.id != (preparedNext?.itemId ?? preparingId) else { return }
        if engine.hasQueuedNext { engine.cancelQueuedNext() }
        prefetchNext()
    }

    /// Keeps the music going past the end of the queue with a radio of the last track.
    private func extendWithAutoplayIfNeeded() {
        guard AppSettings.shared.autoplay, repeatMode == .off, !AppSettings.shared.offlineMode,
              queue.count - currentIndex <= 3, autoplayTask == nil, let seed = queue.last?.song else { return }
        autoplayTask = Task {
            defer { autoplayTask = nil }
            guard let radio = try? await MusicRepository.radio(for: seed) else { return }
            let known = Set(queue.map(\.song.videoId))
            let extra = radio.filter { !known.contains($0.videoId) }.prefix(25).map { QueueItem(song: $0, tier: .autoplay) }
            queue.append(contentsOf: extra)
            unshuffledOrder.append(contentsOf: extra.map(\.id))
            queueChanged()
        }
    }

    private func loudnessGain(_ loudnessDb: Double?) -> Float {
        // YouTube reports how far above its reference a track is; turn it down by that much.
        guard AppSettings.shared.normalizeLoudness, let db = loudnessDb, db > 0 else { return 1 }
        return Float(max(0.2, min(1, pow(10, -db / 20))))
    }

    func applyEqualizer() {
        let settings = AppSettings.shared
        engine.applyEqualizer(enabled: settings.equalizerEnabled, bands: settings.equalizerBands,
                              preamp: settings.equalizerPreamp, balance: settings.balance)
    }

    /// Keeps the Offline Vault under the size limit, oldest first, never
    /// touching the current or next track. A limit of 0 means Unlimited.
    private func trimStreamCache() {
        let limitMB = AppSettings.shared.audioCacheLimitMB
        guard limitMB > 0 else { return }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: streamCache, includingPropertiesForKeys: keys) else { return }
        let keep = [currentSong, handoffTarget()?.song].compactMap { $0.map { cacheFile(for: $0).deletingPathExtension().lastPathComponent } }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        var total = 0
        let limit = limitMB * 1_000_000
        for file in sorted {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if total > limit, !keep.contains(where: file.lastPathComponent.hasPrefix) { try? fm.removeItem(at: file) }
        }
    }

    var streamCacheBytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: streamCache, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clearStreamCache() {
        let keep = currentSong.map { cacheFile(for: $0).deletingPathExtension().lastPathComponent }
        for file in (try? FileManager.default.contentsOfDirectory(at: streamCache, includingPropertiesForKeys: nil)) ?? []
        where keep.map(file.lastPathComponent.hasPrefix) != true {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Songs currently stored in the Offline Vault (newest played first).
    func cachedSongs() -> [Song] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: streamCache, includingPropertiesForKeys: keys) else { return [] }
        var known: [String: Song] = [:]
        let library = LibraryStore.shared
        for song in library.history.map(\.song) + library.liked + library.playlists.flatMap(\.songs) {
            let key = song.videoId.replacingOccurrences(of: "/", with: "_")
            if known[key] == nil { known[key] = song }
        }
        if let current = currentSong {
            known[current.videoId.replacingOccurrences(of: "/", with: "_")] = current
        }

        let sorted = files
            .filter { $0.pathExtension.lowercased() != "part" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }

        var seen = Set<String>()
        var result: [Song] = []
        for file in sorted {
            var base = file.deletingPathExtension().lastPathComponent
            if base.hasSuffix("-best") { base.removeLast(5) }
            guard let song = known[base], seen.insert(song.videoId).inserted else { continue }
            result.append(song)
        }
        return result
    }

    func removeFromOfflineVault(_ song: Song) {
        if currentSong?.videoId == song.videoId { return }
        try? FileManager.default.removeItem(at: cacheFile(for: song))
        try? FileManager.default.removeItem(at: betterCacheFile(for: song))
    }

    // MARK: Lyrics

    /// The playhead read straight from the engine, for per-frame word highlighting.
    var livePosition: Double { engine.position ?? currentTime }

    /// The file the current song plays from, once there is one, for checking the lyrics against.
    @ObservationIgnored private var playingFile: URL?
    @ObservationIgnored private var lyricsSyncTask: Task<Void, Never>?
    @ObservationIgnored private var lyricsSyncedFor: String?

    /// Checks the shown lyrics against the playing file and moves them when they are confidently
    /// early or late (see `LyricsSync`). Runs once both have arrived, whichever comes second, and
    /// is dropped if the song or the lyrics change in the meantime.
    private func syncLyricsIfReady() {
        guard let song = currentSong, let shown = lyrics, !lyricsLoading, let file = playingFile else { return }
        let key = "\(song.videoId)|\(shown.source)"
        guard lyricsSyncedFor != key else { return }
        lyricsSyncedFor = key
        lyricsSyncTask?.cancel()
        lyricsSyncTask = Task { [weak self] in
            guard let offset = await LyricsSync.offset(file: file, lines: shown.lines, durationSeconds: song.durationSeconds,
                                                       label: "\(song.title) (\(shown.source))"),
                  let self, !Task.isCancelled, self.currentSong?.videoId == song.videoId, self.lyrics == shown else { return }
            self.lyrics = Lyrics(lines: shown.lines.shifted(by: offset), source: shown.source)
        }
    }

    private func loadLyrics(for song: Song) {
        lyricsTask?.cancel()
        lyricsSyncTask?.cancel()
        lyricsSyncedFor = nil
        lyrics = nil
        lyricsRomanization = [:]
        lyricsTranslation = [:]
        lyricsOverlayNote = nil
        lyricsLoading = true
        let settings = AppSettings.shared
        let order = settings.enabledLyricsProviders
        let preferWordSync = settings.preferWordSync
        let duration = song.durationSeconds
        let id = song.videoId
        lyricsTask = Task {
            let found = await LyricsRepository.shared.lyrics(
                for: song, duration: duration, order: order, preferWordSync: preferWordSync
            ) { early in
                // Show the first usable answer while better ones are still coming.
                Task { @MainActor [weak self] in
                    guard let self, self.currentSong?.videoId == id, self.lyricsLoading else { return }
                    self.lyrics = early
                }
            }
            guard !Task.isCancelled, currentSong?.videoId == id else { return }
            lyrics = found ?? lyrics
            lyricsLoading = false
            refreshLyricsOverlay()
            syncLyricsIfReady()
        }
    }

    /// Fetches romanization and/or translation independently so both can be shown together.
    func refreshLyricsOverlay() {
        let settings = AppSettings.shared
        let wantRom = settings.showRomanization
        let wantTrans = settings.showTranslation
        if !wantRom { lyricsRomanization = [:] }
        if !wantTrans { lyricsTranslation = [:] }
        lyricsOverlayNote = nil
        guard (wantRom || wantTrans), let lyrics, let song = currentSong, !lyricsLoading else {
            lyricsOverlayLoading = false
            return
        }
        lyricsOverlayLoading = true
        let targetLang = settings.translationLanguage
        let id = song.videoId
        Task {
            async let romOutcome: LyricsTranslation.Outcome? = wantRom
                ? LyricsTranslation.shared.run(.romanized, videoId: id, lines: lyrics.lines, target: "en")
                : nil
            async let transOutcome: LyricsTranslation.Outcome? = wantTrans
                ? LyricsTranslation.shared.run(.translated, videoId: id, lines: lyrics.lines, target: targetLang)
                : nil

            let (rom, trans) = await (romOutcome, transOutcome)
            guard currentSong?.videoId == id else { return }
            lyricsOverlayLoading = false

            var notes: [String] = []
            if wantRom && settings.showRomanization, let rom {
                switch rom {
                case .done(let texts, _): lyricsRomanization = texts
                case .sameLanguage: lyricsRomanization = [:]; notes.append("Already in Latin script")
                case .unavailable: lyricsRomanization = [:]; notes.append("Romanization unavailable")
                }
            }
            if wantTrans && settings.showTranslation, let trans {
                switch trans {
                case .done(let texts, _): lyricsTranslation = texts
                case .sameLanguage: lyricsTranslation = [:]; notes.append("Already in \(TranslationLanguages.name(targetLang))")
                case .unavailable: lyricsTranslation = [:]; notes.append("Translation unavailable")
                }
            }
            if !notes.isEmpty && lyricsRomanization.isEmpty && lyricsTranslation.isEmpty {
                lyricsOverlayNote = notes.joined(separator: " · ")
            }
        }
    }

    func reloadLyrics() {
        guard let song = currentSong else { return }
        Task {
            await LyricsRepository.shared.forget(song.videoId)
            loadLyrics(for: song)
        }
    }

    // MARK: Sleep timer

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEnd = end
        sleepTask = Task {
            let fadeSeconds = AppSettings.shared.sleepTimerFadeOut ? 10.0 : 0
            let wait = end.timeIntervalSinceNow - fadeSeconds
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            if fadeSeconds > 0 {
                for step in 0..<20 {
                    guard !Task.isCancelled else { engine.masterVolume = 1; return }
                    engine.masterVolume = Float(1 - Double(step + 1) / 20)
                    try? await Task.sleep(nanoseconds: UInt64(fadeSeconds / 20 * 1_000_000_000))
                }
            }
            pause()
            engine.masterVolume = 1
            sleepTimerEnd = nil
        }
    }

    func sleepAfterSong() {
        cancelSleepTimer()
        sleepAfterCurrentSong = true
        queueChanged()
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
        sleepAfterCurrentSong = false
    }

    // MARK: System integration

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                               queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                if type == .began, self?.isPlaying == true { self?.pause() }
                if type == .ended, options.contains(.shouldResume) { self?.resume() }
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                               queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            // Headphones unplugged: stop rather than play out of the speaker.
            MainActor.assumeIsolated { self?.pause() }
        }
        #else
        // macOS has no audio session; the same rule comes from Core Audio's device list.
        OutputDevices.shared.onLost = { [weak self] in
            if self?.isPlaying == true { self?.pause() }
        }
        OutputDevices.shared.onChange = { [weak self] device in self?.engine.setOutput(device: device.id, uid: device.uid) }
        #endif
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
            return .success
        }
        center.likeCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                if let song = self?.currentSong { LibraryStore.shared.toggleLike(song) }
            }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let song = currentSong else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            WidgetBridge.update(song: nil, isPlaying: false, elapsed: 0, duration: 0, tint: nil)
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackSpeed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackSpeed),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = song.albumName { info[MPMediaItemPropertyAlbumTitle] = album }
        if let (id, artwork) = artworkCache, id == song.videoId {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            loadNowPlayingArtwork(for: song)
        }
        // Apple Music's motion artwork on the lock screen (iOS 26).
        info.merge(ArtworkVideoCenter.shared.lockScreenInfo()) { _, new in new }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        let upcoming = queue.dropFirst(min(currentIndex + 1, queue.count)).prefix(5).map {
            QueueItemSnapshot(videoId: $0.song.videoId, title: $0.song.title, artist: $0.song.artist)
        }
        WidgetBridge.update(song: song, isPlaying: isPlaying, elapsed: currentTime, duration: duration,
                            tint: artworkCache?.0 == song.videoId ? palette.hex : nil, upNext: Array(upcoming))
    }

    private func loadNowPlayingArtwork(for song: Song) {
        Task {
            var data: Data?
            if let file = DownloadManager.shared.artworkFile(for: song) {
                data = try? Data(contentsOf: file)
            } else if let url = song.artwork(600) {
                data = try? await URLSession.shared.data(from: url).0
            }
            guard let data, let image = UIImage(data: data), currentSong?.videoId == song.videoId else { return }
            artworkCache = (song.videoId, MPMediaItemArtwork(boundsSize: image.size) { _ in image })
            let small = image.preparingThumbnail(of: CGSize(width: 120, height: 120)) ?? image
            palette = await Task.detached(priority: .utility) { ArtworkPalette.from(small) }.value ?? .fallback
            WidgetBridge.saveArtwork(image)
            updateNowPlaying()
        }
    }
}
