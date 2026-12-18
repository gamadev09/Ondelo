import Foundation

/// A resolved, playable stream for one track.
struct ResolvedStream {
    enum Kind {
        /// An HLS media playlist AVPlayer can play as-is.
        case hls
        /// A direct googlevideo URL. googlevideo throttles one long read to
        /// real time, so it is fetched as parallel ranges (see [ChunkedFetcher]).
        case chunked(contentLength: Int64)
    }

    var url: URL
    var kind: Kind
    var headers: [String: String]
    var expiresAt: Date
    var durationSeconds: Double?
    /// The track's integrated loudness relative to YouTube's reference, for normalisation.
    var loudnessDb: Double?
    var mimeType: String?
    var bitrate: Int?
    var client: String
}

/// Finds a playable stream URL for a video id.
///
/// The Android app leans on InnerTubeX + NewPipe + PO tokens for this; none of
/// it runs on iOS. Measured against googlevideo (Dec 2026):
/// - **VISIONOS** answers catalogue tracks and videos alike with an HLS
///   manifest whose audio renditions (itag 233/234) play natively in AVPlayer,
///   plus direct m4a URLs that serve every range. The primary client.
/// - **IOS** offers HLS for videos only, never for catalogue tracks.
/// - **ANDROID_VR** URLs serve the first ~1 MB and then refuse with 403 — the
///   PO-token wall — so it is only a last resort.
actor StreamResolver {
    static let shared = StreamResolver()

    private var cache: [String: ResolvedStream] = [:]
    private var inFlight: [String: Task<ResolvedStream, Error>] = [:]

    func stream(for videoId: String, quality: AudioQuality) async throws -> ResolvedStream {
        let key = "\(videoId)|\(quality.rawValue)"
        if let hit = cache[key], hit.expiresAt > Date().addingTimeInterval(300) { return hit }
        if let running = inFlight[key] { return try await running.value }
        let task = Task { try await Self.resolve(videoId: videoId, quality: quality) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let stream = try await task.value
        cache[key] = stream
        return stream
    }

    /// Whatever was last resolved for [videoId] (expired or not): enough for
    /// Song Info and loudness on a cached replay.
    func cached(_ videoId: String, quality: AudioQuality) -> ResolvedStream? {
        cache["\(videoId)|\(quality.rawValue)"] ?? cache["\(videoId)|direct|\(quality.rawValue)"]
    }

    /// A direct m4a URL, for downloading.
    func directStream(for videoId: String, quality: AudioQuality) async throws -> ResolvedStream {
        var firstError: Error?
        for client in [PlayerClient.visionOS, .androidVR] {
            do {
                let response = try await InnerTube.shared.player(videoId: videoId, client: client)
                try Self.checkPlayable(response)
                if let stream = Self.direct(from: response, client: client, quality: quality) {
                    cache["\(videoId)|direct|\(quality.rawValue)"] = stream
                    return stream
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? InnerTubeError.noStream
    }

    func forget(_ videoId: String) {
        cache = cache.filter { !$0.key.hasPrefix(videoId + "|") }
    }

    private static func resolve(videoId: String, quality: AudioQuality) async throws -> ResolvedStream {
        var firstError: Error?
        for client in [PlayerClient.visionOS, .ios] {
            do {
                let response = try await InnerTube.shared.player(videoId: videoId, client: client)
                try checkPlayable(response)
                if let hls = try await hls(from: response, client: client, quality: quality) { return hls }
                if client.name == PlayerClient.visionOS.name,
                   let direct = direct(from: response, client: client, quality: quality) {
                    return direct
                }
            } catch {
                playbackLog.error("\(client.name, privacy: .public) failed for \(videoId, privacy: .public): \(String(describing: error), privacy: .public)")
                if firstError == nil { firstError = error }
            }
        }
        do {
            let response = try await InnerTube.shared.player(videoId: videoId, client: .androidVR)
            try checkPlayable(response)
            if let direct = direct(from: response, client: .androidVR, quality: quality) { return direct }
        } catch {
            if firstError == nil { firstError = error }
        }
        throw firstError ?? InnerTubeError.noStream
    }

    private static func checkPlayable(_ response: JSON) throws {
        let status = response["playabilityStatus"]["status"].string ?? "OK"
        guard status == "OK" else {
            let reason = response["playabilityStatus"]["reason"].string
                ?? response["playabilityStatus"]["messages"][0].string
                ?? "This track can't be played (\(status))."
            throw InnerTubeError.unplayable(reason)
        }
    }

    private static func meta(_ response: JSON) -> (duration: Double?, loudness: Double?, expires: Date) {
        let duration = response["videoDetails"]["lengthSeconds"].double
        let loudness = response["playerConfig"]["audioConfig"]["loudnessDb"].double
        let expiresIn = response["streamingData"]["expiresInSeconds"].double ?? 21_000
        return (duration, loudness, Date().addingTimeInterval(expiresIn))
    }

    /// Picks the audio-only rendition out of an HLS master playlist.
    private static func hls(from response: JSON, client: PlayerClient, quality: AudioQuality) async throws -> ResolvedStream? {
        guard let manifest = response["streamingData"]["hlsManifestUrl"].string,
              let manifestURL = URL(string: manifest) else { return nil }
        var request = URLRequest(url: manifestURL)
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await InnerTube.shared.session.data(for: request)
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        // #EXT-X-MEDIA:URI="…/itag/234/…",TYPE=AUDIO,…
        var renditions: [(itag: Int, url: URL)] = []
        for line in text.split(separator: "\n") where line.hasPrefix("#EXT-X-MEDIA") && line.contains("TYPE=AUDIO") {
            guard let start = line.range(of: "URI=\""),
                  let end = line[start.upperBound...].firstIndex(of: "\"") else { continue }
            let uri = String(line[start.upperBound..<end])
            guard let url = URL(string: uri, relativeTo: manifestURL)?.absoluteURL else { continue }
            let itag = uri.range(of: #"/itag/(\d+)/"#, options: .regularExpression)
                .flatMap { Int(uri[$0].filter(\.isNumber)) } ?? 0
            if !renditions.contains(where: { $0.itag == itag }) { renditions.append((itag, url)) }
        }
        guard !renditions.isEmpty else { return nil }
        // 233 = ~48 kbps HE-AAC, 234 = ~128 kbps AAC-LC.
        let sorted = renditions.sorted { $0.itag < $1.itag }
        let pick = quality == .low ? sorted.first! : (sorted.first { $0.itag == 234 } ?? sorted.last!)
        let info = meta(response)
        return ResolvedStream(url: pick.url, kind: .hls, headers: [:], expiresAt: info.expires,
                              durationSeconds: info.duration, loudnessDb: info.loudness,
                              mimeType: "AAC (HLS)", bitrate: pick.itag == 233 ? 48_000 : 128_000,
                              client: client.name)
    }

    private static func direct(from response: JSON, client: PlayerClient, quality: AudioQuality) -> ResolvedStream? {
        let formats = response["streamingData"]["adaptiveFormats"].array.filter {
            ($0["mimeType"].string ?? "").hasPrefix("audio/mp4") && $0["url"].string != nil
        }.sorted { ($0["bitrate"].int ?? 0) < ($1["bitrate"].int ?? 0) }
        guard let format = quality == .low ? formats.first : formats.last,
              let urlString = format["url"].string, let url = URL(string: urlString) else { return nil }
        let length = Int64(format["contentLength"].string ?? "") ?? 0
        let info = meta(response)
        return ResolvedStream(url: url, kind: .chunked(contentLength: length),
                              headers: ["User-Agent": client.userAgent],
                              expiresAt: info.expires, durationSeconds: info.duration, loudnessDb: info.loudness,
                              mimeType: format["mimeType"].string, bitrate: format["bitrate"].int,
                              client: client.name)
    }
}

/// Fetches a googlevideo URL as parallel byte ranges — one long read is
/// throttled to roughly real time, while short ranges come back at line speed.
enum ChunkedFetcher {
    static let chunkSize: Int64 = 512 * 1024
    static let parallelism = 4

    /// Downloads [stream] to [destination], reporting progress 0…1.
    static func download(_ stream: ResolvedStream, to destination: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        guard case .chunked(var total) = stream.kind else { throw InnerTubeError.noStream }
        if total == 0 { total = try await probeLength(stream) }
        guard total > 0 else { throw InnerTubeError.noStream }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let writer = try ChunkWriter(url: destination)
        let offsets = Array(stride(from: Int64(0), to: total, by: Int(chunkSize)))

        try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
            var next = 0
            var written: Int64 = 0
            func enqueue() {
                guard next < offsets.count else { return }
                let offset = offsets[next]
                next += 1
                group.addTask {
                    (offset, try await fetch(stream, from: offset, to: min(offset + chunkSize, total) - 1))
                }
            }
            for _ in 0..<parallelism { enqueue() }
            while let (offset, data) = try await group.next() {
                try await writer.write(data, at: offset)
                written += Int64(data.count)
                progress(Double(written) / Double(total))
                enqueue()
            }
        }
        try await writer.close()
    }

    private static func fetch(_ stream: ResolvedStream, from start: Int64, to end: Int64) async throws -> Data {
        var lastError: Error = InnerTubeError.noStream
        for attempt in 0..<3 {
            try Task.checkCancellation()
            var request = URLRequest(url: stream.url)
            stream.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            do {
                let (data, response) = try await InnerTube.shared.session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 206 || code == 200 { return data }
                lastError = InnerTubeError.http(code)
                if code == 403 || code == 404 { break }
            } catch {
                lastError = error
            }
            try await Task.sleep(nanoseconds: UInt64(300_000_000 * (attempt + 1)))
        }
        throw lastError
    }

    private static func probeLength(_ stream: ResolvedStream) async throws -> Int64 {
        var request = URLRequest(url: stream.url)
        stream.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await InnerTube.shared.session.data(for: request)
        let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
        return range.split(separator: "/").last.flatMap { Int64($0) } ?? 0
    }
}

/// Serialises out-of-order chunk writes into one file.
private actor ChunkWriter {
    private let handle: FileHandle

    init(url: URL) throws { handle = try FileHandle(forWritingTo: url) }

    func write(_ data: Data, at offset: Int64) throws {
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func close() throws { try handle.close() }
}
