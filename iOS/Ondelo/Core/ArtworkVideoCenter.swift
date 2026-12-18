import AVFoundation
import CryptoKit
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

/// The playing song's Apple Music motion artwork, shared by the full-screen player and the lock
/// screen. The player streams the HLS straight away; the lock screen (iOS 26's
/// `MPMediaItemAnimatedArtwork`) needs a local file, so each video is also saved once, in the
/// caches, as a plain MP4.
@MainActor
@Observable
final class ArtworkVideoCenter {
    static let shared = ArtworkVideoCenter()

    /// The square video and the 3:4 one, for the song in `songId`.
    private(set) var square: URL?
    private(set) var tall: URL?
    private(set) var songId: String?

    /// Saved copies for the lock screen.
    @ObservationIgnored private(set) var squareFile: SavedVideo?
    @ObservationIgnored private(set) var tallFile: SavedVideo?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lockScreenArtwork: (id: String, square: AnyObject?, tall: AnyObject?)?

    struct SavedVideo {
        let file: URL
        let preview: UIImage
    }

    /// Looks the song's video up, then saves it for the lock screen; `changed` runs whenever
    /// something new is ready, so the now-playing info can be sent again.
    func load(songId: String, title: String, artist: String, album: String?, changed: @escaping @MainActor () -> Void) {
        guard songId != self.songId else { return }
        task?.cancel()
        self.songId = songId
        square = nil
        tall = nil
        squareFile = nil
        tallFile = nil
        lockScreenArtwork = nil
        changed()
        task = Task {
            guard let found = await AnimatedArtworkService.shared.videoURL(title: title, artist: artist, album: album),
                  !Task.isCancelled else { return }
            let tallURL = await AnimatedArtworkService.shared.tallVideo(for: found)
            square = found == tallURL ? nil : found
            tall = tallURL
            changed()
            if let square, let saved = await Self.save(square, maxPixels: 1100), !Task.isCancelled {
                squareFile = saved
                changed()
            }
            if let tallURL, let saved = await Self.save(tallURL, maxPixels: 1100), !Task.isCancelled {
                tallFile = saved
                changed()
            }
        }
    }

    /// The lock-screen entries for `info`, once a video is saved (iOS 26 and later).
    func lockScreenInfo() -> [String: Any] {
        guard #available(iOS 26.0, macOS 26.0, *), let songId else { return [:] }
        let supported = Set(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)
        if lockScreenArtwork?.id != songId
            || (lockScreenArtwork?.square == nil && squareFile != nil)
            || (lockScreenArtwork?.tall == nil && tallFile != nil) {
            lockScreenArtwork = (songId, squareFile.map { Self.artwork($0, id: "\(songId)-1x1") },
                                 tallFile.map { Self.artwork($0, id: "\(songId)-3x4") })
        }
        var info: [String: Any] = [:]
        if let square = lockScreenArtwork?.square, supported.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) {
            info[MPNowPlayingInfoProperty1x1AnimatedArtwork] = square
        }
        if let tall = lockScreenArtwork?.tall, supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = tall
        }
        return info
    }

    @available(iOS 26.0, macOS 26.0, *)
    private static func artwork(_ saved: SavedVideo, id: String) -> MPMediaItemAnimatedArtwork {
        let file = saved.file
        let preview = saved.preview
        return MPMediaItemAnimatedArtwork(artworkID: id,
                                          previewImageRequestHandler: { _, done in done(preview) },
                                          videoAssetFileURLRequestHandler: { _, done in done(file) })
    }

    // MARK: - Saving

    private static var folder: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("motion-art", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Saves one rendition of an HLS video as a local MP4 and grabs its first frame.
    private static func save(_ playlist: URL, maxPixels: Int) async -> SavedVideo? {
        let name = SHA256.hash(data: Data(playlist.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let target = folder.appendingPathComponent("\(name).mp4")
        if !FileManager.default.fileExists(atPath: target.path) {
            guard await download(playlist, maxPixels: maxPixels, to: target) else { return nil }
            prune(keeping: target)
        }
        guard let preview = await firstFrame(of: target) else {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
        return SavedVideo(file: target, preview: preview)
    }

    /// Picks the rendition closest to `maxPixels` wide, then joins its init segment and media
    /// segments (fragmented MP4) and rewrites them as one ordinary MP4.
    private static func download(_ master: URL, maxPixels: Int, to target: URL) async -> Bool {
        guard let masterText = await text(master) else { return false }
        var media = master
        if masterText.contains("#EXT-X-STREAM-INF") {
            var best: (url: URL, width: Int)?
            let lines = masterText.components(separatedBy: .newlines)
            for (i, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
                guard i + 1 < lines.count, let url = URL(string: lines[i + 1].trimmingCharacters(in: .whitespaces), relativeTo: master) else { continue }
                var width = 0
                if let r = line.range(of: #"RESOLUTION=(\d+)x"#, options: .regularExpression) {
                    width = Int(line[r].dropFirst("RESOLUTION=".count).dropLast()) ?? 0
                }
                // The largest that fits, else the smallest above it.
                if let b = best {
                    let better = width <= maxPixels ? (b.width > maxPixels || width > b.width) : (b.width > maxPixels && width < b.width)
                    if better { best = (url, width) }
                } else {
                    best = (url, width)
                }
            }
            guard let best else { return false }
            media = best.url.absoluteURL
        }
        guard let mediaText = (media == master ? masterText : await text(media)) else { return false }
        var parts: [URL] = []
        for line in mediaText.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MAP"), let r = line.range(of: #"URI="[^"]+""#, options: .regularExpression) {
                let uri = line[r].dropFirst(5).dropLast()
                if let url = URL(string: String(uri), relativeTo: media) { parts.insert(url.absoluteURL, at: 0) }
            } else if !line.isEmpty, !line.hasPrefix("#"), let url = URL(string: line, relativeTo: media) {
                parts.append(url.absoluteURL)
            }
        }
        // Only fragmented MP4 can be joined end to end; transport streams are left to the screen.
        guard !parts.isEmpty, !parts.contains(where: { $0.pathExtension.lowercased() == "ts" }) else { return false }
        let joined = folder.appendingPathComponent(UUID().uuidString + ".mp4")
        FileManager.default.createFile(atPath: joined.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: joined) }
        guard let handle = try? FileHandle(forWritingTo: joined) else { return false }
        for part in parts {
            guard !Task.isCancelled, let (data, response) = try? await URLSession.shared.data(from: part),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else {
                try? handle.close()
                return false
            }
            handle.write(data)
        }
        try? handle.close()
        // Rewrite as a plain MP4 the system can loop; fall back to the joined fragments.
        let asset = AVURLAsset(url: joined)
        if #available(iOS 18.0, *), let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) {
            do {
                try await export.export(to: target, as: .mp4)
                return true
            } catch {}
        }
        try? FileManager.default.removeItem(at: target)
        return (try? FileManager.default.copyItem(at: joined, to: target)) != nil
    }

    private static func text(_ url: URL) async -> String? {
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func firstFrame(of file: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        guard let (image, _) = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Keeps the 16 most recent videos.
    private static func prune(keeping: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.filter { $0.pathExtension == "mp4" && $0 != keeping }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(15) { try? fm.removeItem(at: file) }
    }
}
