import Foundation

/// Shared HTTP for lyrics providers: short timeouts, a generic agent.
enum LyricsHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = ["User-Agent": "Sonora-iOS/1.0", "Accept": "application/json"]
        return URLSession(configuration: config)
    }()

    static func get(_ base: String, _ query: [String: String?] = [:]) async -> Data? {
        guard var components = URLComponents(string: base) else { return nil }
        let items = query.compactMap { key, value in value.flatMap { $0.isEmpty ? nil : URLQueryItem(name: key, value: $0) } }
        if !items.isEmpty { components.queryItems = items.sorted { $0.name < $1.name } }
        guard let url = components.url, let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    static func string(_ base: String, _ query: [String: String?] = [:]) async -> String? {
        await get(base, query).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func json(_ base: String, _ query: [String: String?] = [:]) async -> JSON? {
        await get(base, query).flatMap { try? JSON(data: $0) }
    }
}

// MARK: - lrc.red

/// Apple TTML by ISRC: search the catalogue, match the exact recording,
/// then fetch `s/<ISRC>.ttml`. Port of the Kotlin `LrcRed`.
enum LrcRed {
    static func lyrics(_ q: LyricsQueryInfo) async -> [LyricLine]? {
        guard let search = await LyricsHTTP.json("https://lrc.red/search.json", ["q": "\(q.title) \(q.artist)"]),
              let isrc = best(search["hits"].array, title: q.title, artist: q.artist, seconds: q.seconds),
              let ttml = await LyricsHTTP.string("https://lrc.red/s/\(isrc).ttml") else { return nil }
        let lines = TtmlLyrics.parse(ttml)
        return lines.isEmpty ? nil : lines
    }

    private static let versionWords: Set<String> = [
        "live", "remix", "remixed", "mix", "acoustic", "unplugged", "instrumental", "karaoke", "cappella", "acapella",
        "demo", "edit", "version", "cover", "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "extended",
    ]

    static func best(_ hits: [JSON], title: String, artist: String, seconds: Int) -> String? {
        let wantedTitle = core(title)
        let wantedVersion = version(title)
        let wantedArtists = artists(artist)
        func distance(_ hit: JSON) -> Double {
            guard seconds > 0, let d = hit["duration"].double else { return 0 }
            return abs(d - Double(seconds))
        }
        return hits.filter { hit in
            guard let name = hit["title"].string, let isrc = hit["isrc"].string,
                  isrc.range(of: #"^[A-Z]{2}[A-Z0-9]{3}\d{7}$"#, options: .regularExpression) != nil else { return false }
            return core(name) == wantedTitle && version(name) == wantedVersion
                && (wantedArtists.isEmpty || !artists(hit["artist"].string ?? "").isDisjoint(with: wantedArtists))
                && distance(hit) <= 3
        }
        .min { distance($0) < distance($1) }?["isrc"].string
    }

    private static let bracketed = #"[(\[][^)\]]*[)\]]"#

    private static func core(_ title: String) -> String {
        let stripped = title.replacingOccurrences(of: bracketed, with: " ", options: .regularExpression)
        let head = stripped.components(separatedBy: " - ").first ?? stripped
        let value = LyricsQuery.normalized(head)
        return value.isEmpty ? LyricsQuery.normalized(title) : value
    }

    private static func version(_ title: String) -> Set<String> {
        let ns = title as NSString
        let regex = try! NSRegularExpression(pattern: bracketed)
        var extras = regex.matches(in: title, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }.joined(separator: " ")
        if let dash = title.range(of: " - ") { extras += " " + title[dash.upperBound...] }
        return Set(LyricsQuery.normalized(extras).split(separator: " ").map(String.init).filter(versionWords.contains))
    }

    private static func artists(_ artist: String) -> Set<String> {
        let parts = artist.replacingOccurrences(
            of: #"\s*(?:,|&|;|/|\s+and\s+|\s+x\s+|\s+with\s+|\s+feat\.?\s+|\s+ft\.?\s+)\s*"#, with: "\u{1}",
            options: [.regularExpression, .caseInsensitive]).split(separator: "\u{1}")
        return Set(parts.map { LyricsQuery.normalized(String($0)) }.filter { !$0.isEmpty })
    }
}

// MARK: - BetterLyrics

/// Apple Music timings through BetterLyrics (answers come wrapped as `{"ttml": …}`).
enum BetterLyrics {
    static func lyrics(_ q: LyricsQueryInfo) async -> [LyricLine]? {
        guard let body = await LyricsHTTP.string("https://lyrics-api.boidu.dev/getLyrics", [
            "s": q.title, "a": q.artist, "d": q.seconds > 0 ? String(q.seconds) : nil, "al": q.album,
        ]) else { return nil }
        return ProviderLyrics.parse(body)
    }
}

// MARK: - LyricsPlus

/// Syllable timings from the LyricsPlus mirrors, raced; the last mirror that
/// answered is asked first next time. Port of the Kotlin `LyricsPlus`.
enum LyricsPlus {
    private static let mirrors = [
        "https://lyricsplus.binimum.org",
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.atomix.one",
        "https://lyricsplus.prjktla.workers.dev",
        "https://lyricsplus-seven.vercel.app",
        "https://lyrics-plus-backend.vercel.app",
    ]

    static func lyrics(_ q: LyricsQueryInfo) async -> [LyricLine]? {
        await withTaskGroup(of: [LyricLine]?.self) { group in
            for host in mirrors {
                group.addTask { await fetch(host, q) }
            }
            for await lines in group {
                if let lines, !lines.isEmpty {
                    group.cancelAll()
                    return lines
                }
            }
            return nil
        }
    }

    private static func fetch(_ host: String, _ q: LyricsQueryInfo) async -> [LyricLine]? {
        guard let json = await LyricsHTTP.json("\(host)/v2/lyrics/get", [
            "title": q.title, "artist": q.artist, "duration": q.seconds > 0 ? String(q.seconds) : nil, "album": q.album,
        ]) else { return nil }
        let lines = parse(json)
        return lines.isEmpty ? nil : lines
    }

    static func parse(_ response: JSON) -> [LyricLine] {
        var types: [String: String] = [:]
        if let agents = response["metadata"]["agents"].object {
            for (id, agent) in agents {
                let agent = JSON(agent)
                if let type = agent["type"].string { types[agent["alias"].string ?? id] = type }
            }
        }
        var sung: [(LyricLine, String?)] = []
        for line in response["lyrics"].array {
            guard let start = line["time"].int else { continue }
            let runs = line["syllabus"].array.compactMap { syllable -> TimedRun? in
                guard let text = syllable["text"].string, let time = syllable["time"].int else { return nil }
                return TimedRun(startMs: time, endMs: time + (syllable["duration"].int ?? 0), raw: text)
            }
            let words = wordsFromRuns(runs, spacingIsExplicit: true)
            let singer = line["element"]["singer"].string
            if let first = words.first {
                sung.append((LyricLine(timeMs: min(start, first.startMs), text: words.map(\.text).joined(separator: " "),
                                       words: words), singer))
            } else if let text = line["text"].string?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
                let duration = line["duration"].int ?? 0
                sung.append((LyricLine(timeMs: start, text: text, sungUntilMs: duration > 0 ? start + duration : nil), singer))
            }
        }
        sung.sort { ($0.0.timeMs ?? 0) < ($1.0.timeMs ?? 0) }
        let sides = lineAlignments(singers: sung.map(\.1), types: types)
        return sung.enumerated().map { index, pair in
            var line = pair.0
            line.alignment = sides[index]
            return line
        }.finalized()
    }
}

// MARK: - Unison

/// Listener-contributed lyrics (TTML, word LRC or plain). Port of the Kotlin `Unison`.
enum Unison {
    static func lyrics(_ q: LyricsQueryInfo) async -> [LyricLine]? {
        guard let json = await LyricsHTTP.json("https://unison.boidu.dev/lyrics", [
            "song": q.title, "artist": q.artist, "album": q.album, "duration": q.seconds > 0 ? String(q.seconds) : nil,
        ]), json["success"].raw as? Bool == true else { return nil }
        let data = json["data"]
        guard let text = data["lyrics"].string, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let lines: [LyricLine]
        if data["format"].string?.lowercased() == "ttml" {
            lines = TtmlLyrics.parse(text)
        } else if data["syncType"].string?.lowercased() == "plain" {
            lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.enumerated().map { LyricLine(id: $0.offset, timeMs: nil, text: $0.element) }
        } else {
            let enhanced = EnhancedLrc.parse(text)
            lines = enhanced.isEmpty ? LrcLib.parseLrc(text).finalized() : enhanced
        }
        return lines.isEmpty ? nil : lines
    }
}

// MARK: - KuGou

/// Line LRC from KuGou: find the song's hash, then its lyric candidates,
/// then download (base64). Port of the Kotlin `KuGou`.
enum KuGou {
    static func lyrics(_ q: LyricsQueryInfo) async -> [LyricLine]? {
        let keyword = "\(strip(q.title)) - \(strip(q.artist))"
        var candidate: JSON?
        if let songs = await LyricsHTTP.json("https://mobileservice.kugou.com/api/v3/search/song", [
            "version": "9108", "plat": "0", "pagesize": "8", "showtype": "0", "keyword": keyword,
        ]) {
            let hashes = songs["data"]["info"].array
                .filter { q.seconds <= 0 || abs(($0["duration"].int ?? -1) - q.seconds) <= 8 }
                .sorted { abs(($0["duration"].int ?? 0) - q.seconds) < abs(($1["duration"].int ?? 0) - q.seconds) }
                .compactMap { $0["hash"].string }
            for hash in hashes.prefix(3) {
                if let found = await search(["hash": hash]) { candidate = found; break }
            }
        }
        if candidate == nil {
            candidate = await search(["keyword": keyword, "duration": q.seconds > 0 ? String(q.seconds * 1000) : nil])
        }
        guard let candidate, let id = candidate["id"].string, let key = candidate["accesskey"].string,
              let download = await LyricsHTTP.json("https://lyrics.kugou.com/download", [
                  "fmt": "lrc", "charset": "utf8", "client": "pc", "ver": "1", "id": id, "accesskey": key,
              ]),
              let content = download["content"].string, let data = Data(base64Encoded: content),
              let lrc = String(data: data, encoding: .utf8) else { return nil }
        let cleaned = stripCredits(lrc)
        guard !isInstrumentalNotice(cleaned) else { return nil }
        let lines = LrcLib.parseLrc(cleaned).finalized()
        return lines.isEmpty ? nil : lines
    }

    private static func search(_ query: [String: String?]) async -> JSON? {
        var params: [String: String?] = ["ver": "1", "man": "yes", "client": "pc"]
        params.merge(query) { $1 }
        return await LyricsHTTP.json("https://lyrics.kugou.com/search", params)?["candidates"].array.first
    }

    private static func strip(_ value: String) -> String {
        let stripped = value.replacingOccurrences(of: #"[(（].*?[)）]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? value : stripped
    }

    /// Drops the "作词 : …" credit lines KuGou puts at the head and tail.
    static func stripCredits(_ lrc: String) -> String {
        let stamped = lrc.components(separatedBy: .newlines)
            .filter { $0.range(of: #"^\[\d{2}:\d{2}\.\d{2,3}\].*"#, options: .regularExpression) != nil }
        guard !stamped.isEmpty else { return "" }
        let credit = #".+\][^\[]+[:：].+"#
        func isCredit(_ line: String) -> Bool { line.range(of: credit, options: .regularExpression) != nil }
        let headLimit = min(30, stamped.count - 1)
        let headCut = (0...headLimit).reversed().first { isCredit(stamped[$0]) }.map { $0 + 1 } ?? 0
        let body = Array(stamped.dropFirst(headCut))
        guard !body.isEmpty else { return "" }
        let tailLimit = min(30, body.count - 1)
        let tailCut = (0...tailLimit).first { isCredit(body[body.count - 1 - $0]) }.map { $0 + 1 } ?? 0
        return body.dropLast(tailCut).joined(separator: "\n")
    }

    private static func isInstrumentalNotice(_ lrc: String) -> Bool {
        let lines = lrc.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"\[\d{2}:\d{2}\.\d{2,3}\]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return !lines.isEmpty && lines.allSatisfy { $0.range(of: "纯音乐.*欣赏", options: .regularExpression) != nil }
    }
}
