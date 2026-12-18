import Foundation

/// Declaration order is the default order. Unison leads because its entries are synced by hand,
/// then BetterLyrics: the same order as the Kotlin apps.
enum LyricsProvider: String, CaseIterable, Identifiable, Codable {
    case unison = "Unison"
    case betterLyrics = "BetterLyrics"
    case lrcRed = "lrc.red"
    case lyricsPlus = "LyricsPlus"
    case youtube = "YouTube Music"
    case kugou = "KuGou"
    case lrclib = "LRCLIB"

    var id: String { rawValue }

    var wordSynced: Bool {
        switch self {
        case .lrcRed, .betterLyrics, .lyricsPlus, .unison: return true
        case .youtube, .kugou, .lrclib: return false
        }
    }

    var detail: String {
        switch self {
        case .lrcRed: return "Apple timings by recording, syllable by syllable"
        case .betterLyrics: return "Apple Music timings, word by word"
        case .lyricsPlus: return "Syllable by syllable, on community mirrors"
        case .unison: return "Contributed by listeners, so it has what nobody licensed"
        case .youtube: return "Timed lyrics from the playing video's Lyrics tab"
        case .kugou: return "Whole lines, strong outside the English catalogue"
        case .lrclib: return "Whole lines only, and always up"
        }
    }
}

struct LyricsQueryInfo: Sendable {
    var videoId: String
    var title: String
    var artist: String
    var primaryArtist: String
    var album: String?
    var seconds: Int
}

/// Finds lyrics for a track by asking every enabled provider at once. The
/// first usable answer is shown straight away (`onUpdate`); the search stops
/// as soon as no provider still running could beat the best answer so far.
/// Word-synced beats line-synced beats plain; ties go to the user's order.
/// Port of the Kotlin `LyricsRepository.pickConcurrent`.
actor LyricsRepository {
    static let shared = LyricsRepository()

    private var cache: [String: Lyrics] = [:]

    func lyrics(for song: Song, duration: Double?, order: [LyricsProvider], preferWordSync: Bool,
                onUpdate: @escaping @Sendable (Lyrics) -> Void = { _ in }) async -> Lyrics? {
        if let hit = cache[song.videoId] { return hit }
        let sequence = preferWordSync ? order.filter(\.wordSynced) + order.filter { !$0.wordSynced } : order
        guard !sequence.isEmpty else { return nil }
        let query = LyricsQueryInfo(videoId: song.videoId, title: LyricsQuery.title(song.title),
                                    artist: LyricsQuery.artist(song.artist), primaryArtist: LyricsQuery.primaryArtist(song.artist),
                                    album: song.albumName, seconds: Int(duration ?? song.durationSeconds ?? 0))

        func score(_ lyrics: Lyrics) -> Int { preferWordSync ? lyrics.tier : min(lyrics.tier, 1) }
        func best(_ provider: LyricsProvider) -> Int { preferWordSync && provider.wordSynced ? 2 : 1 }

        let winner: Lyrics? = await withTaskGroup(of: (Int, Lyrics?).self) { group in
            for (index, provider) in sequence.enumerated() {
                group.addTask { (index, await Self.fetch(provider, query)) }
            }
            var results = [Lyrics?](repeating: nil, count: sequence.count)
            var done = [Bool](repeating: false, count: sequence.count)
            var shownTier = -1
            for await (index, found) in group {
                done[index] = true
                if let found, found.lines.contains(where: { !$0.text.isEmpty }) {
                    results[index] = found
                    if found.tier > shownTier {
                        shownTier = found.tier
                        onUpdate(found)
                    }
                }
                // The best finished answer, by (score, earlier in order).
                guard let leader = results.indices.filter({ results[$0] != nil })
                    .max(by: { (score(results[$0]!), -$0) < (score(results[$1]!), -$1) }) else { continue }
                let leaderKey = (score(results[leader]!), -leader)
                let beatable = sequence.indices.contains { j in
                    !done[j] && (best(sequence[j]), -j) > leaderKey
                }
                if !beatable {
                    group.cancelAll()
                    return results[leader]
                }
            }
            return nil
        }
        if let winner { cache[song.videoId] = winner }
        return winner
    }

    func forget(_ videoId: String) { cache[videoId] = nil }

    private static func fetch(_ provider: LyricsProvider, _ q: LyricsQueryInfo) async -> Lyrics? {
        let lines: [LyricLine]?
        switch provider {
        case .lrcRed: lines = await LrcRed.lyrics(q)
        case .betterLyrics: lines = await BetterLyrics.lyrics(q)
        case .lyricsPlus: lines = await LyricsPlus.lyrics(q)
        case .unison: lines = await Unison.lyrics(q)
        case .kugou: lines = await KuGou.lyrics(q)
        case .youtube: return await YouTubeLyrics.lyrics(videoId: q.videoId)
        case .lrclib: return await LrcLib.lyrics(title: q.title, artist: q.primaryArtist, duration: Double(q.seconds))
        }
        guard let lines, !lines.isEmpty, !Task.isCancelled else { return nil }
        return Lyrics(lines: lines, source: provider.rawValue)
    }
}

enum LrcLib {
    private static let base = "https://lrclib.net/api"
    private static var session: URLSession { LyricsHTTP.session }

    static func lyrics(title: String, artist: String, duration: Double?) async -> Lyrics? {
        let cleanTitle = clean(title)
        let primaryArtist = clean(artist).components(separatedBy: CharacterSet(charactersIn: ",&"))
            .first?.trimmingCharacters(in: .whitespaces) ?? artist
        let seconds = Int(duration ?? 0)

        if seconds > 0, let exact = await get(title: cleanTitle, artist: primaryArtist, seconds: seconds) {
            return exact
        }
        return await search(title: cleanTitle, artist: primaryArtist, seconds: seconds)
    }

    private static func get(title: String, artist: String, seconds: Int) async -> Lyrics? {
        var components = URLComponents(string: "\(base)/get")!
        components.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist),
                                 .init(name: "duration", value: String(seconds))]
        guard let url = components.url, let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, let json = try? JSON(data: data) else { return nil }
        return parseHit(json)
    }

    private static func search(title: String, artist: String, seconds: Int) async -> Lyrics? {
        var components = URLComponents(string: "\(base)/search")!
        components.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
        guard let url = components.url, let (data, _) = try? await session.data(from: url),
              let json = try? JSON(data: data) else { return nil }
        let hits = json.array.filter { hit in
            guard seconds > 0, let d = hit["duration"].double else { return true }
            return abs(d - Double(seconds)) <= 6
        }
        let synced = hits.first { ($0["syncedLyrics"].string ?? "").isEmpty == false }
        return (synced ?? hits.first).flatMap(parseHit)
    }

    private static func parseHit(_ hit: JSON) -> Lyrics? {
        if let synced = hit["syncedLyrics"].string, !synced.isEmpty {
            let lines = parseLrc(synced)
            if !lines.isEmpty { return Lyrics(lines: lines.finalized(), source: "LRCLIB") }
        }
        if let plain = hit["plainLyrics"].string, !plain.isEmpty {
            let lines = plain.components(separatedBy: .newlines).enumerated()
                .map { LyricLine(id: $0.offset, timeMs: nil, text: $0.element) }
            return Lyrics(lines: lines, source: "LRCLIB")
        }
        return nil
    }

    /// `[mm:ss.xx]text`, including compressed `[t1][t2]chorus` lines.
    static func parseLrc(_ lrc: String) -> [LyricLine] {
        let stamp = try! NSRegularExpression(pattern: #"\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]"#)
        var lines: [(Int, String)] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = stamp.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length)
                .replacingOccurrences(of: #"<\d+:\d{2}(?:\.\d+)?>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let minutes = Int(ns.substring(with: m.range(at: 1))) ?? 0
                let secs = Int(ns.substring(with: m.range(at: 2))) ?? 0
                var fraction = 0
                if m.range(at: 3).location != NSNotFound {
                    let f = ns.substring(with: m.range(at: 3))
                    fraction = f.count == 2 ? (Int(f) ?? 0) * 10 : f.count == 1 ? (Int(f) ?? 0) * 100 : Int(f) ?? 0
                }
                lines.append((minutes * 60_000 + secs * 1000 + fraction, text))
            }
        }
        return lines.sorted { $0.0 < $1.0 }.enumerated().map { LyricLine(id: $0.offset, timeMs: $0.element.0, text: $0.element.1) }
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*[\(\[](feat\.?|ft\.?|with|official|lyric|audio|video|remaster)[^\)\]]*[\)\]]"#,
                               with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }
}

enum YouTubeLyrics {
    static func lyrics(videoId: String) async -> Lyrics? {
        guard let next = try? await InnerTube.shared.next(videoId: videoId) else { return nil }
        let tabs = next.collect("tabRenderer")
        let lyricsTab = tabs.first { $0["title"].string?.caseInsensitiveCompare("Lyrics") == .orderedSame }
            ?? (tabs.count > 1 ? tabs[1] : nil)
        guard let endpoint = lyricsTab?.first("browseEndpoint"), let browseId = endpoint["browseId"].string else {
            return nil
        }
        let params = endpoint["params"].string
        if let mobile = try? await InnerTube.shared.browseMobile(browseId, params: params) {
            if let timed = timed(mobile) { return timed }
            if let plain = plain(mobile) { return plain }
        }
        if let web = try? await InnerTube.shared.browse(browseId, params: params) { return plain(web) }
        return nil
    }

    private static func timed(_ page: JSON) -> Lyrics? {
        guard let data = page.findArray("timedLyricsData") else { return nil }
        let lines = data.compactMap { line -> (Int, String)? in
            let text = (line["lyricLine"].string ?? "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, let start = line["cueRange"]["startTimeMilliseconds"].int else { return nil }
            return (start, text)
        }.sorted { $0.0 < $1.0 }
        guard !lines.isEmpty else { return nil }
        return Lyrics(lines: lines.enumerated().map { LyricLine(id: $0.offset, timeMs: $0.element.0, text: $0.element.1) },
                      source: "YouTube Music")
    }

    private static func plain(_ page: JSON) -> Lyrics? {
        guard let shelf = page.first("musicDescriptionShelfRenderer") else { return nil }
        let text = shelf["description"].runs
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.contains(where: { !$0.isEmpty }) else { return nil }
        return Lyrics(lines: lines.enumerated().map { LyricLine(id: $0.offset, timeMs: nil, text: $0.element) },
                      source: "YouTube Music")
    }
}
