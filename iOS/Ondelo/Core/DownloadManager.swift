import Foundation
import Observation

/// Offline downloads: m4a files fetched in googlevideo-sized chunks, stored in
/// Documents/Downloads with a JSON index (the Android `DownloadStore`).
@Observable
@MainActor
final class DownloadManager {
    static let shared = DownloadManager()

    enum State: Equatable {
        case queued
        case downloading(Double)
        case failed(String)
    }

    private(set) var downloaded: [Song] = []
    private(set) var active: [String: State] = [:]
    /// The songs behind [active], for showing titles while they download.
    private(set) var activeSongs: [String: Song] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var pending: [Song] = []
    private let maxConcurrent = 2

    let folder: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var indexFile: URL { folder.appendingPathComponent("index.json") }

    private init() {
        if let data = try? Data(contentsOf: indexFile),
           let songs = try? JSONDecoder().decode([Song].self, from: data) {
            downloaded = songs.filter { song in
                song.localFile.map { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? false
            }
        }
    }

    func fileURL(for song: Song) -> URL? {
        guard let entry = downloaded.first(where: { $0.videoId == song.videoId }), let name = entry.localFile else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func isDownloaded(_ song: Song) -> Bool { downloaded.contains { $0.videoId == song.videoId } }

    func state(of song: Song) -> State? { active[song.videoId] }

    func download(_ songs: [Song]) {
        for song in songs where !isDownloaded(song) && active[song.videoId] == nil {
            active[song.videoId] = .queued
            activeSongs[song.videoId] = song
            pending.append(song)
        }
        pump()
    }

    func retry(_ id: String) {
        guard let song = activeSongs[id], case .failed = active[id] else { return }
        active[id] = nil
        download([song])
    }

    func cancel(_ song: Song) {
        tasks[song.videoId]?.cancel()
        tasks[song.videoId] = nil
        pending.removeAll { $0.videoId == song.videoId }
        active[song.videoId] = nil
        activeSongs[song.videoId] = nil
        pump()
    }

    func delete(_ song: Song) {
        if let url = fileURL(for: song) { try? FileManager.default.removeItem(at: url) }
        downloaded.removeAll { $0.videoId == song.videoId }
        saveIndex()
    }

    func deleteAll() {
        downloaded.forEach { song in song.localFile.map { try? FileManager.default.removeItem(at: folder.appendingPathComponent($0)) } }
        downloaded.removeAll()
        saveIndex()
    }

    var totalBytes: Int64 {
        downloaded.compactMap(\.localFile).reduce(0) { total, name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private func pump() {
        while tasks.count < maxConcurrent, !pending.isEmpty {
            let song = pending.removeFirst()
            tasks[song.videoId] = Task { [weak self] in await self?.run(song) }
        }
    }

    private func run(_ song: Song) async {
        let id = song.videoId
        active[id] = .downloading(0)
        let name = "\(id).m4a"
        let temp = folder.appendingPathComponent(name + ".part")
        do {
            let quality = AppSettings.shared.downloadQuality
            let stream = try await StreamResolver.shared.directStream(for: id, quality: quality)
            try await ChunkedFetcher.download(stream, to: temp) { value in
                Task { @MainActor in DownloadManager.shared.active[id] = .downloading(value) }
            }
            let final = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: temp, to: final)
            var saved = song
            saved.localFile = name
            if saved.durationText == nil, let d = stream.durationSeconds {
                saved.durationText = String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)
            }
            await cacheArtwork(for: saved)
            downloaded.removeAll { $0.videoId == id }
            downloaded.insert(saved, at: 0)
            active[id] = nil
            activeSongs[id] = nil
            saveIndex()
            playbackLog.info("downloaded \(id, privacy: .public) via \(stream.client, privacy: .public)")
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: temp)
            active[id] = nil
            activeSongs[id] = nil
        } catch {
            try? FileManager.default.removeItem(at: temp)
            active[id] = .failed(error.localizedDescription)
            playbackLog.error("download failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        tasks[id] = nil
        pump()
    }

    /// Keeps the cover offline too, so Now Playing has art without a network.
    private func cacheArtwork(for song: Song) async {
        guard let url = song.artwork(544),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        try? data.write(to: folder.appendingPathComponent("\(song.videoId).jpg"))
    }

    func artworkFile(for song: Song) -> URL? {
        let url = folder.appendingPathComponent("\(song.videoId).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(downloaded) { try? data.write(to: indexFile, options: .atomic) }
    }
}
