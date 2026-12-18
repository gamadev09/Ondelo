import AVFoundation
import Foundation

/// What a file really holds, read from the file and not from what its source promised
/// (Android's `NerdStats`).
struct AudioFormatInfo: Equatable, Sendable {
    var codec: String
    var lossless: Bool
    var atmos: Bool
    var bits: Int?
    var sampleRate: Double
    var channels: Int
    var kbps: Int?
    var seconds: Double

    /// Better than a CD: past 16 bits or past 48 kHz.
    var hiRes: Bool { lossless && ((bits ?? 0) > 16 || sampleRate > 48_000) }

    /// The player's badge. Ordinary streams get none.
    var badge: String? {
        if atmos { return "Dolby Atmos" }
        if hiRes { return "Hi-Res Lossless" }
        if lossless { return "Lossless" }
        return (kbps ?? 0) >= 256 ? "High Quality" : nil
    }

    /// "FLAC · 24-bit · 44.1 kHz · 1613 kbps"
    var detail: String {
        [codec, bits.map { "\($0)-bit" }, "\((sampleRate / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz",
         channels > 2 ? "\(channels) channels" : nil, kbps.map { "\($0.formatted(.number.grouping(.never))) kbps" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Atmos can't be told from ordinary surround by the codec, so files an addon declared
    /// as Atmos carry it in their name (see `AddonStreams.download`).
    init?(_ file: URL) {
        guard let audio = try? AVAudioFile(forReading: file) else { return nil }
        let description = audio.fileFormat.streamDescription.pointee
        seconds = Double(audio.length) / audio.processingFormat.sampleRate
        if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, seconds > 1 {
            kbps = Int(Double(size) * 8 / seconds / 1000)
        }
        sampleRate = description.mSampleRate
        channels = Int(description.mChannelsPerFrame)
        atmos = false
        lossless = false
        switch description.mFormatID {
        case kAudioFormatFLAC, kAudioFormatAppleLossless:
            codec = description.mFormatID == kAudioFormatFLAC ? "FLAC" : "ALAC"
            lossless = true
            bits = [1: 16, 2: 20, 3: 24, 4: 32][description.mFormatFlags]
        case kAudioFormatLinearPCM:
            codec = "PCM"
            lossless = true
            bits = Int(description.mBitsPerChannel)
        case kAudioFormatEnhancedAC3, kAudioFormatAC3:
            codec = "Dolby Digital Plus"
            atmos = AddonStreams.isAtmosFile(file)
        case kAudioFormatMPEGLayer3: codec = "MP3"
        case kAudioFormatOpus: codec = "Opus"
        default: codec = "AAC"
        }
    }
}

/// Finds one recording among another catalogue's rows (the strict half of Android's `TrackMatcher`).
/// A wrong match plays the wrong song, so anything doubtful is no match.
enum RecordingMatch {
    /// [rows] that are this very recording, best first.
    static func ranked(_ rows: [Song], for song: Song, seconds: Double) -> [Song] {
        let wanted = parse(song.title)
        let artists = names(song.artist)
        guard !wanted.core.isEmpty, !artists.isEmpty else { return [] }
        let scored: [(Song, Double)] = rows.compactMap { row in
            let got = parse(row.title)
            guard got.core == wanted.core, got.versions == wanted.versions,
                  let length = row.durationSeconds, abs(length - seconds) <= 3 else { return nil }
            let theirs = names(row.artist)
            guard !artists.isDisjoint(with: theirs) else { return nil }
            var score = -abs(length - seconds)
            if got.featuring == wanted.featuring { score += 20 }
            if artists == theirs { score += 5 }
            if let a = song.albumName, let b = row.albumName, LyricsQuery.normalized(a) == LyricsQuery.normalized(b) { score += 10 }
            return (row, score)
        }
        // A version with a guest verse isn't the one without it, when both are there.
        let exact = scored.filter { $0.1 >= 17 }
        return (exact.isEmpty ? scored : exact).sorted { $0.1 > $1.1 }.map(\.0)
    }

    struct Title: Equatable {
        var core: String
        var versions: Set<String>
        var featuring: Bool
    }

    static func parse(_ raw: String) -> Title {
        var text = raw.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
        var versions: Set<String> = []
        var featuring = false
        func classify(_ segment: String) {
            let words = words(segment)
            if let first = words.first, ["feat", "ft", "featuring", "with"].contains(first) { featuring = true; return }
            if neutral.contains(words.joined()) { return }
            let marks = words.filter(versionWords.contains)
            // Two remixes, or two live takes, are only the same when they're named the same.
            if !marks.isEmpty { versions.insert(words.filter { !noise.contains($0) }.joined(separator: " ")) }
        }
        while let range = text.range(of: #"[(\[][^()\[\]]*[)\]]"#, options: .regularExpression) {
            classify(String(text[range].dropFirst().dropLast()))
            text.replaceSubrange(range, with: " ")
        }
        while let range = text.range(of: #"\s+[-–—|]+\s+"#, options: [.regularExpression, .backwards]) ?? text.range(of: #"\s+[-–—|]+\s+.*$"#, options: .regularExpression) {
            classify(String(text[range.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " -–—|")))
            text = String(text[..<range.lowerBound])
        }
        if let range = text.range(of: #"\s(feat|ft|featuring)\b.*"#, options: .regularExpression) {
            featuring = true
            text.removeSubrange(range)
        }
        return Title(core: words(text).filter { $0 != "and" }.joined(), versions: versions, featuring: featuring)
    }

    private static func words(_ text: String) -> [String] {
        text.split { $0.isWhitespace || $0 == "." || $0 == "·" }.map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
    }

    private static func names(_ value: String) -> Set<String> {
        let split = LyricsQuery.artist(value).replacingOccurrences(
            of: #"\s*(?:[,&/;·|、，×]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
        return Set(split.split(separator: "\n").map { LyricsQuery.normalized(String($0)) }.filter { !$0.isEmpty })
    }

    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley", "live", "concert", "unplugged", "acoustic",
        "instrumental", "karaoke", "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem", "cover", "demo", "reprise",
        "remake", "rework", "extended", "edit", "version", "mix", "dub", "vip", "session", "sessions", "sped", "slowed", "reverb",
        "nightcore", "lofi", "orchestral", "symphonic", "part", "pt", "chapter",
    ]
    private static let neutral: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion", "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion", "deluxeversion", "originaltrack",
    ]
    private static let noise: Set<String> = ["official", "video", "audio", "the", "remastered", "remaster", "explicit"]
}
