import Foundation

// Lossless playback from addons (port of the parts of Android's AddonClient / AddonStream that
// decide what gets asked for and how the answer is fetched).
//
// Three things stood between an addon's lossless tier and the speaker:
//  1. Nothing asked for it. An addon that gates lossless behind a `quality` setting answers with
//     its own default — usually a lossy one — unless the host sends the setting. Like Android, the
//     manifest's declared defaults go on every request, then `quality` is set to the best option
//     the addon lists (the first one; "lossless" when it lists none).
//  2. The answer can be a manifest rather than a file: `"manifest": "dash"` or `"hls"` (or the
//     older `mediaType`). Those are fetched segment by segment and joined into one file.
//  3. The file was always saved as `.m4a`, and iOS opens audio by its extension, so a FLAC (or
//     MP3, WAV…) stream failed to open. The real type is now read off the file's first bytes.

enum AddonStreams {
    struct Answer {
        let url: URL
        /// `dash`, `hls`, or nil for a plain file.
        let manifest: String?
        /// The addon calls it Dolby Atmos.
        var atmos = false
    }

    // MARK: Asking

    /// What an addon's manifest offers.
    struct Policy: Equatable {
        struct Option: Hashable { var value: String; var label: String }
        /// Best first, as the addon lists them.
        var qualities: [Option] = []
    }

    static func policy(for baseURL: String) async -> Policy? {
        guard let manifest = await manifest(baseURL) else { return nil }
        let options = manifest["settings"].array.first { $0["key"].string == "quality" }?["options"].array ?? []
        return Policy(qualities: options.compactMap { option in
            (scalar(option["value"]) ?? scalar(option)).map { .init(value: $0, label: scalar(option["label"]) ?? $0) }
        })
    }

    /// The query an addon expects: its declared defaults, then [picked] or the best quality, then
    /// whether Dolby Atmos is welcome. `auto` means "where there is a mix, else stereo".
    static func settingsQuery(for baseURL: String, picked: String? = nil, atmos: Bool) async -> [URLQueryItem] {
        guard let manifest = await manifest(baseURL) else {
            return [URLQueryItem(name: "quality", value: picked ?? "LOSSLESS")] + (atmos ? [URLQueryItem(name: "atmos", value: "auto")] : [])
        }
        var params: [(String, String)] = []
        func set(_ key: String, _ value: String) {
            params.removeAll { $0.0 == key }
            params.append((key, value))
        }
        var qualityOptions: [String] = []
        for setting in manifest["settings"].array {
            guard let key = setting["key"].string, !key.isEmpty else { continue }
            if let value = scalar(setting["default"]) { set(key, value) }
            if key == "quality" {
                qualityOptions = setting["options"].array.compactMap { scalar($0["value"]) ?? scalar($0) }
            }
        }
        set("quality", picked.flatMap { qualityOptions.contains($0) ? $0 : nil } ?? qualityOptions.first ?? "LOSSLESS")
        let atmosSetting = manifest["settings"].array.first { $0["key"].string == "atmos" }
        if atmos {
            if !params.contains(where: { $0.0 == "atmos" }) { set("atmos", "auto") }
        } else if let atmosSetting {
            let off = atmosSetting["options"].array.compactMap { scalar($0["value"]) }
                .first { ["0", "false", "off", "no", "none", "never", "stereo"].contains($0.lowercased()) }
            set("atmos", off ?? "0")
        }
        return params.map { URLQueryItem(name: $0.0, value: $0.1) }
    }

    /// Reads `/stream/{id}`'s answer, refusing errors and DRM.
    static func answer(from json: JSON) throws -> Answer {
        if let error = json["error"].string, !error.isEmpty { throw InnerTubeError.unplayable(error) }
        // A flag, or the name of a scheme. `JSON.string` reads `false` as "0".
        let scheme = (json["encrypted"].string ?? "").lowercased()
        if !["", "0", "false", "none"].contains(scheme) {
            throw InnerTubeError.unplayable("This addon only serves protected (DRM) audio.")
        }
        guard let raw = json["url"].string ?? json["streamURL"].string, let url = URL(string: raw) else {
            throw InnerTubeError.noStream
        }
        let declared = (json["manifest"].string ?? json["mediaType"].string ?? "").lowercased()
        let mime = (json["mimeType"].string ?? "").lowercased()
        let path = url.path.lowercased()
        var manifest: String?
        if declared.contains("dash") || mime.contains("dash") || path.hasSuffix(".mpd") { manifest = "dash" }
        else if declared.contains("hls") || mime.contains("mpegurl") || path.hasSuffix(".m3u8") { manifest = "hls" }
        let said = (["quality", "streamQuality", "audioQuality", "format", "audioMode", "codec", "fileCodec"].compactMap { json[$0].string }
            + json["audioModes"].array.compactMap(\.string)).joined(separator: " ")
        return Answer(url: url, manifest: manifest, atmos: saysAtmos(said))
    }

    static func saysAtmos(_ text: String) -> Bool {
        text.range(of: #"atmos|dolby|eac3[_-]?joc|ec-?3"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static var manifests: [String: JSON] = [:]
    private static let lock = NSLock()

    private static func manifest(_ base: String) async -> JSON? {
        if let cached = lock.withLock({ manifests[base] }) { return cached }
        guard let url = URL(string: base + "/manifest.json"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSON(data: data) else { return nil }
        lock.withLock { manifests[base] = json }
        return json
    }

    private static func scalar(_ json: JSON) -> String? {
        if let s = json.string { return s }
        if let b = json.bool, json.int == nil { return b ? "true" : "false" }
        if let i = json.int { return String(i) }
        return nil
    }

    // MARK: Fetching

    /// Gets the answer onto disk next to `cache` and returns the file, named for what it holds.
    static func download(_ answer: Answer, cache: URL) async throws -> URL {
        // Its own name, so a cancelled fetch can't take a newer one's file with it.
        let raw = cache.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".download")
        defer { try? FileManager.default.removeItem(at: raw) }
        switch answer.manifest {
        case "dash": try await join(try await dashSegments(answer.url), to: raw)
        case "hls": try await join(try await hlsSegments(answer.url), to: raw)
        default: try await SourceRegistry.plainDownload(answer.url, to: raw)
        }
        let named = answer.atmos ? atmosName(cache) : cache.deletingPathExtension()
        let target = named.appendingPathExtension(sniffExtension(raw))
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: raw, to: target)
        return target
    }

    private static let atmosMark = "-atmos"
    static func isAtmosFile(_ file: URL) -> Bool { file.deletingPathExtension().lastPathComponent.hasSuffix(atmosMark) }
    private static func atmosName(_ cache: URL) -> URL {
        let plain = cache.deletingPathExtension()
        return plain.deletingLastPathComponent().appendingPathComponent(plain.lastPathComponent + atmosMark)
    }

    /// A file already fetched for `cache`, whatever its extension turned out to be.
    static func existing(for cache: URL, atmos: Bool) -> URL? {
        if atmos {
            let candidate = atmosName(cache).appendingPathExtension("m4a")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        for ext in ["flac", "m4a", "mp3", "wav", "aiff", "caf"] {
            let candidate = cache.deletingPathExtension().appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// The extension iOS needs to open the file, from its first bytes.
    static func sniffExtension(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "m4a" }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 12)) ?? Data())
        func starts(_ text: String, at offset: Int = 0) -> Bool {
            let bytes = Array(text.utf8)
            return head.count >= offset + bytes.count && Array(head[offset..<offset + bytes.count]) == bytes
        }
        if starts("fLaC") { return "flac" }
        if starts("RIFF") { return "wav" }
        if starts("FORM") { return "aiff" }
        if starts("caff") { return "caf" }
        if starts("ftyp", at: 4) { return "m4a" }
        if starts("ID3") || (head.count >= 2 && head[0] == 0xFF && head[1] & 0xE0 == 0xE0) { return "mp3" }
        return "m4a"
    }

    private static func join(_ parts: [URL], to file: URL) async throws {
        guard !parts.isEmpty else { throw InnerTubeError.noStream }
        if parts.contains(where: { $0.pathExtension.lowercased() == "ts" }) {
            throw InnerTubeError.unplayable("This addon streams MPEG-TS, which can't be played here.")
        }
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        // A few at a time, written in order.
        for start in stride(from: 0, to: parts.count, by: 6) {
            try Task.checkCancellation()
            let batch = Array(parts[start..<min(start + 6, parts.count)])
            let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                for (index, part) in batch.enumerated() {
                    group.addTask {
                        let (data, response) = try await URLSession.shared.data(from: part)
                        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                            throw InnerTubeError.http(http.statusCode)
                        }
                        return (index, data)
                    }
                }
                var chunks = [Data](repeating: Data(), count: batch.count)
                for try await (index, data) in group { chunks[index] = data }
                return chunks
            }
            for chunk in chunks { try handle.write(contentsOf: chunk) }
        }
    }

    // MARK: HLS

    private static func hlsSegments(_ playlist: URL) async throws -> [URL] {
        var media = playlist
        var text = try await fetchText(playlist)
        if text.contains("#EXT-X-STREAM-INF") {
            // The highest-bandwidth rendition is the lossless one.
            let lines = text.components(separatedBy: .newlines)
            var best: (URL, Int)?
            for (i, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") && i + 1 < lines.count {
                let bandwidth = attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? 0
                if let url = URL(string: lines[i + 1].trimmingCharacters(in: .whitespaces), relativeTo: playlist),
                   bandwidth >= (best?.1 ?? -1) {
                    best = (url.absoluteURL, bandwidth)
                }
            }
            guard let best else { throw InnerTubeError.noStream }
            media = best.0
            text = try await fetchText(media)
        }
        var parts: [URL] = []
        for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("#EXT-X-KEY"), !(line.contains("METHOD=NONE")) {
                throw InnerTubeError.unplayable("This addon only serves protected (DRM) audio.")
            }
            if line.hasPrefix("#EXT-X-MAP"), let uri = attribute("URI", in: line), let url = URL(string: uri, relativeTo: media) {
                parts.insert(url.absoluteURL, at: 0)
            } else if !line.isEmpty, !line.hasPrefix("#"), let url = URL(string: line, relativeTo: media) {
                parts.append(url.absoluteURL)
            }
        }
        return parts
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: name + "=") else { return nil }
        var rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            rest = rest.dropFirst()
            return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
        }
        return String(rest.prefix { $0 != "," })
    }

    // MARK: DASH

    /// The segments of the best audio representation: SegmentTemplate (with or without a
    /// SegmentTimeline), SegmentList, or a single BaseURL file.
    private static func dashSegments(_ mpd: URL) async throws -> [URL] {
        let text = try await fetchText(mpd)
        guard let data = text.data(using: .utf8) else { throw InnerTubeError.noStream }
        let parser = MPDParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse(), let rep = parser.bestRepresentation() else { throw InnerTubeError.noStream }
        if parser.protected { throw InnerTubeError.unplayable("This addon only serves protected (DRM) audio.") }

        let base = rep.baseURL.flatMap { URL(string: $0, relativeTo: mpd)?.absoluteURL } ?? mpd
        func resolve(_ path: String, number: Int? = nil, time: Int? = nil) -> URL? {
            var p = path.replacingOccurrences(of: "$RepresentationID$", with: rep.id)
                .replacingOccurrences(of: "$Bandwidth$", with: String(rep.bandwidth))
            if let number { p = substitute(p, "Number", number) }
            if let time { p = substitute(p, "Time", time) }
            return URL(string: p, relativeTo: base)?.absoluteURL
        }
        if let template = rep.template {
            var parts: [URL] = []
            if let initPath = template.initialization, let url = resolve(initPath) { parts.append(url) }
            var number = template.startNumber
            if !template.timeline.isEmpty {
                var time = 0
                for entry in template.timeline {
                    if let t = entry.t { time = t }
                    for _ in 0...max(entry.r, 0) {
                        if let url = resolve(template.media, number: number, time: time) { parts.append(url) }
                        time += entry.d
                        number += 1
                    }
                }
            } else {
                let seconds = parser.durationSeconds ?? 0
                let segment = Double(template.duration) / Double(max(template.timescale, 1))
                let count = segment > 0 ? Int((seconds / segment).rounded(.up)) : 0
                for _ in 0..<count {
                    if let url = resolve(template.media, number: number) { parts.append(url) }
                    number += 1
                }
            }
            return parts
        }
        if !rep.segmentList.isEmpty {
            return ([rep.listInitialization].compactMap { $0 } + rep.segmentList).compactMap { URL(string: $0, relativeTo: base)?.absoluteURL }
        }
        return [base]
    }

    /// `$Number$`, or `$Number%05d$`.
    private static func substitute(_ path: String, _ name: String, _ value: Int) -> String {
        var result = path.replacingOccurrences(of: "$\(name)$", with: String(value))
        while let start = result.range(of: "$\(name)%"), let end = result[start.upperBound...].range(of: "$") {
            let format = "%" + result[start.upperBound..<end.lowerBound]
            result.replaceSubrange(start.lowerBound..<end.upperBound, with: String(format: String(format), value))
        }
        return result
    }

    private static func fetchText(_ url: URL) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw InnerTubeError.http(http.statusCode) }
        guard let text = String(data: data, encoding: .utf8) else { throw InnerTubeError.noStream }
        return text
    }
}

/// Just enough of an MPD to find the best audio representation's segments.
private final class MPDParser: NSObject, XMLParserDelegate {
    struct Template {
        var initialization: String?
        var media = ""
        var startNumber = 1
        var timescale = 1
        var duration = 0
        var timeline: [(t: Int?, d: Int, r: Int)] = []
    }
    struct Representation {
        var id = ""
        var bandwidth = 0
        var audio = true
        var baseURL: String?
        var template: Template?
        var segmentList: [String] = []
        var listInitialization: String?
    }

    private(set) var representations: [Representation] = []
    private(set) var durationSeconds: Double?
    private(set) var protected = false

    private var setTemplate: Template?
    private var setAudio = true
    private var setBaseURL: String?
    private var current: Representation?
    private var text = ""
    private var inTemplate: Bool = false

    func bestRepresentation() -> Representation? {
        let audio = representations.filter(\.audio)
        return (audio.isEmpty ? representations : audio).max { $0.bandwidth < $1.bandwidth }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String] = [:]) {
        text = ""
        switch name {
        case "MPD":
            durationSeconds = a["mediaPresentationDuration"].flatMap(Self.isoDuration)
        case "AdaptationSet":
            let type = (a["contentType"] ?? a["mimeType"] ?? "audio").lowercased()
            setAudio = type.contains("audio")
            setTemplate = nil
            setBaseURL = nil
        case "ContentProtection":
            protected = true
        case "Representation":
            var rep = Representation()
            rep.id = a["id"] ?? ""
            rep.bandwidth = Int(a["bandwidth"] ?? "") ?? 0
            rep.audio = setAudio && !(a["mimeType"]?.lowercased().contains("video") ?? false)
            rep.template = setTemplate
            rep.baseURL = setBaseURL
            current = rep
        case "SegmentTemplate":
            var t = (current?.template ?? setTemplate) ?? Template()
            if let v = a["initialization"] { t.initialization = v }
            if let v = a["media"] { t.media = v }
            if let v = a["startNumber"].flatMap(Int.init) { t.startNumber = v }
            if let v = a["timescale"].flatMap(Int.init) { t.timescale = v }
            if let v = a["duration"].flatMap(Int.init) { t.duration = v }
            if current != nil { current?.template = t } else { setTemplate = t }
            inTemplate = true
        case "S" where inTemplate:
            let entry = (t: a["t"].flatMap(Int.init), d: Int(a["d"] ?? "") ?? 0, r: Int(a["r"] ?? "") ?? 0)
            if current != nil { current?.template?.timeline.append(entry) } else { setTemplate?.timeline.append(entry) }
        case "Initialization":
            current?.listInitialization = a["sourceURL"]
        case "SegmentURL":
            if let media = a["media"] { current?.segmentList.append(media) }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "BaseURL":
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if current != nil { current?.baseURL = value } else { setBaseURL = value }
        case "SegmentTemplate":
            inTemplate = false
        case "Representation":
            if let current { representations.append(current) }
            current = nil
        default:
            break
        }
        text = ""
    }

    /// `PT3M25.5S` → 205.5.
    static func isoDuration(_ value: String) -> Double? {
        guard let t = value.range(of: "T") else { return nil }
        var total = 0.0, number = ""
        for ch in value[t.upperBound...] {
            if ch.isNumber || ch == "." { number.append(ch); continue }
            let n = Double(number) ?? 0
            switch ch {
            case "H": total += n * 3600
            case "M": total += n * 60
            case "S": total += n
            default: break
            }
            number = ""
        }
        return total
    }
}
