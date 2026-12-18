import Foundation

/// One timed piece of a word (a syllable), as character offsets into the word.
struct LyricSyllable: Hashable, Codable {
    var startMs: Int
    var endMs: Int
    var startChar: Int
    var endChar: Int

    /// Drops empty pieces and makes them tile the word exactly; fewer than two
    /// pieces carry no extra information, so they're dropped too.
    static func normalized(_ parts: [LyricSyllable], length: Int) -> [LyricSyllable] {
        let usable = parts.filter { $0.endChar > $0.startChar && $0.startChar < length }
            .sorted { $0.startChar < $1.startChar }
        guard usable.count >= 2 else { return [] }
        return usable.enumerated().map { index, part in
            LyricSyllable(startMs: part.startMs, endMs: max(part.startMs, part.endMs),
                          startChar: index == 0 ? 0 : part.startChar,
                          endChar: index + 1 < usable.count ? usable[index + 1].startChar : length)
        }
    }
}

struct LyricWord: Hashable, Codable {
    var startMs: Int
    var endMs: Int
    var text: String
    var syllables: [LyricSyllable] = []

    /// How many characters (fractional) have been sung at [positionMs].
    func charsSung(at positionMs: Int) -> Double {
        let length = Double(text.count)
        if positionMs <= startMs { return 0 }
        if positionMs >= endMs { return length }
        if syllables.isEmpty {
            return Double(positionMs - startMs) / Double(max(endMs - startMs, 1)) * length
        }
        for syllable in syllables {
            if positionMs < syllable.startMs { return Double(syllable.startChar) }
            if positionMs < syllable.endMs {
                let through = Double(positionMs - syllable.startMs) / Double(max(syllable.endMs - syllable.startMs, 1))
                return Double(syllable.startChar) + through * Double(syllable.endChar - syllable.startChar)
            }
        }
        return length
    }
}

enum LyricAlignment: String, Hashable, Codable { case start, end }

/// Background vocals sung under a line (TTML `x-bg` spans).
struct BackgroundVocal: Hashable, Codable {
    var text: String
    var words: [LyricWord]
}

struct LyricLine: Hashable, Identifiable, Codable {
    var id: Int
    /// Start of the line in milliseconds; nil when the lyrics are unsynced.
    var timeMs: Int?
    var text: String
    var words: [LyricWord] = []
    /// When the singing stops, if the source says so.
    var sungUntilMs: Int? = nil
    var background: BackgroundVocal? = nil
    var alignment: LyricAlignment = .start

    /// An instrumental break: shown as breathing dots.
    var isGap: Bool { text.isEmpty && timeMs != nil }
    var isWordSynced: Bool { !words.isEmpty }
    var endMs: Int? { sungUntilMs ?? words.last?.endMs }

    init(id: Int = 0, timeMs: Int?, text: String, words: [LyricWord] = [], sungUntilMs: Int? = nil,
         background: BackgroundVocal? = nil, alignment: LyricAlignment = .start) {
        self.id = id
        self.timeMs = timeMs
        self.text = text
        self.words = words
        self.sungUntilMs = sungUntilMs
        self.background = background
        self.alignment = alignment
    }
}

struct Lyrics: Hashable, Codable {
    var lines: [LyricLine]
    var source: String
    var isSynced: Bool { lines.contains { ($0.timeMs ?? 0) > 0 } }
    var isWordSynced: Bool { lines.contains { $0.isWordSynced } }

    /// 2 word-synced, 1 line-synced, 0 plain.
    var tier: Int { isWordSynced ? 2 : isSynced ? 1 : 0 }
}

extension Array where Element == LyricLine {
    /// Sorted, with breathing gaps for long instrumental breaks, renumbered.
    func finalized(gaps: Bool = true) -> [LyricLine] {
        let sorted = self.sorted { ($0.timeMs ?? 0) < ($1.timeMs ?? 0) }
        var out: [LyricLine] = []
        let minGap = 4000
        if gaps, let first = sorted.first?.timeMs, first >= minGap { out.append(LyricLine(timeMs: 0, text: "")) }
        for (index, line) in sorted.enumerated() {
            out.append(line)
            guard gaps, index + 1 < sorted.count, let end = line.endMs, let start = line.timeMs,
                  let next = sorted[index + 1].timeMs else { continue }
            if next - end >= minGap, end > start { out.append(LyricLine(timeMs: end, text: "")) }
        }
        return out.enumerated().map { index, line in
            var line = line
            line.id = index
            return line
        }
    }
}

/// Groups timed text runs into words. Runs that carry their own spaces (or
/// when `spacingIsExplicit`) are glued into one word until a space; CJK and
/// Thai never glue. Port of the Kotlin `wordsFromRuns`.
struct TimedRun {
    var startMs: Int
    var endMs: Int
    var raw: String
}

func wordsFromRuns(_ runs: [TimedRun], spacingIsExplicit: Bool = false) -> [LyricWord] {
    let glue = spacingIsExplicit || runs.contains { $0.raw.contains(where: \.isWhitespace) }
    var words: [LyricWord] = []
    var current = ""
    var parts: [LyricSyllable] = []
    var start = 0
    var end = 0

    func flush() {
        if !current.isEmpty {
            words.append(LyricWord(startMs: start, endMs: max(start, end), text: current,
                                   syllables: LyricSyllable.normalized(parts, length: current.count)))
        }
        current = ""
        parts = []
    }

    for run in runs {
        let content = run.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if content.isEmpty { flush(); continue }
        let joins = glue && !current.isEmpty && !(run.raw.first?.isWhitespace ?? false)
            && !(current.last?.isUnspacedScript ?? false) && !(content.first?.isUnspacedScript ?? false)
        if !joins { flush() }
        if current.isEmpty {
            start = run.startMs
            end = run.startMs
        }
        let from = current.count
        current += content
        let runEnd = max(run.startMs, run.endMs)
        parts.append(LyricSyllable(startMs: run.startMs, endMs: runEnd, startChar: from, endChar: current.count))
        end = max(end, runEnd)
        if !glue || (run.raw.last?.isWhitespace ?? false) { flush() }
    }
    flush()
    return words
}

private extension Character {
    var isUnspacedScript: Bool {
        guard let scalar = unicodeScalars.first?.value else { return false }
        return (0x3400...0x9FFF).contains(scalar) || (0x3040...0x30FF).contains(scalar)
            || (0x3000...0x303F).contains(scalar) || (0xFF00...0xFFEF).contains(scalar)
            || (0x0E00...0x0E7F).contains(scalar)
    }
}

/// Which side each line sits on in a duet. Port of the Kotlin `lineAlignments`.
func lineAlignments(singers: [String?], types: [String: String]) -> [LyricAlignment] {
    var left = true
    var lastVoice: String?
    var rightward = 0
    var placed = 0
    let sides: [LyricAlignment] = singers.map { singer in
        guard let singer, !singer.isEmpty else { return .start }
        let type = types[singer] ?? (singer == "v1000" ? "group" : singer == "v2000" ? "other" : "person")
        placed += 1
        if type == "group" { return .start }
        if lastVoice == nil { left = type != "other" } else if singer != lastVoice { left.toggle() }
        lastVoice = singer
        if !left { rightward += 1 }
        return left ? .start : .end
    }
    guard placed > 0, Double(rightward) / Double(placed) >= 0.85 else { return sides }
    return sides.map { $0 == .start ? .end : .start }
}

enum LyricsQuery {
    private static let credits: [NSRegularExpression] = [
        #"\s*[(\[]\s*(feat|ft|featuring|with|con)\b[^)\]]*[)\]]"#,
        #"\s+(feat|ft|featuring)\.?\s+.*$"#,
        #"\s*[(\[]\s*(official\s*)?(music\s*)?(video|audio|visuali[sz]er|lyrics?\s*video|lyrics?|m/?v|hd|hq|4k|full\s*song|video\s*oficial|audio\s*oficial|letra\s*oficial|letra|video\s*lyric)\s*[)\]]"#,
        #"\s*\|\s*(official|video\s*oficial|audio\s*oficial|letra).*$"#,
        #"\s*[(\[]\s*(official|oficial)\s*[)\]]"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    static func title(_ value: String) -> String {
        var name = value
        for pattern in credits {
            name = pattern.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: " ")
        }
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,-–—|"))
        return name.isEmpty ? value.trimmingCharacters(in: .whitespaces) : name
    }

    static func artist(_ value: String) -> String {
        var name = value
        if name.hasSuffix(" - Topic") { name = String(name.dropLast(8)) }
        name = name.replacingOccurrences(of: #"\s*VEVO$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? value : name
    }

    static func primaryArtist(_ value: String) -> String {
        let cleaned = artist(value)
        let first = cleaned.replacingOccurrences(
            of: #"\s*(?:,|&|\bx\b|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\bcon\b)\s*.*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        return first.isEmpty ? cleaned : first
    }

    /// Lower-cased, accent-free, punctuation as spaces.
    static func normalized(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let mapped = String(folded.map { $0.isLetter || $0.isNumber ? $0 : " " })
        return mapped.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
