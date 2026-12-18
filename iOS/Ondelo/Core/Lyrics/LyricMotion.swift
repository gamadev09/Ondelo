import Foundation

// The timing half of the lyric sweep, ported from BitChord-iOS (GPL-3.0, like Sonora):
// BitChordKit/Sources/Lyrics/Model/LyricLine.swift and GrowingWord.swift, which in turn port
// Android's ui/player/PlayerLyrics.kt. Positions are counted in UTF-16 units, the unit TextKit
// lays text out in, so the sweep can cut inside a word on any script.

/// How long a sung word takes to rise, and to settle back once it's past.
let lyricRiseMs: Float = 700

/// Smoothstep.
func lyricSmooth(_ fraction: Float) -> Float { fraction * fraction * (3 - 2 * fraction) }

private func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T { min(max(value, low), high) }

private extension String {
    var utf16Length: Int { utf16.count }

    /// UTF-16 offset of `needle` at or after `from`.
    func utf16Index(of needle: String, from: Int) -> Int? {
        let ns = self as NSString
        guard from <= ns.length, !needle.isEmpty else { return nil }
        let found = ns.range(of: needle, options: [], range: NSRange(location: from, length: ns.length - from))
        return found.location == NSNotFound ? nil : found.location
    }
}

/// One voice as the sweep draws it: a lyric line, its answering vocal, or a translation or
/// romanization that borrows the line's timing (it can't keep the original's word boundaries,
/// so it takes the original's progress through its characters instead).
final class SweepLine: Equatable {
    let timeMs: Int
    let text: String
    let words: [LyricWord]
    let sungUntilMs: Int?
    /// The voice whose progress this one follows (translations, romanizations).
    let timing: SweepLine?
    /// Where each of `words` sits in `text`, as UTF-16 ranges (walked, so repeats line up).
    let wordSpans: [Range<Int>]
    /// Words held long enough to be animated letter by letter.
    let growingWords: [GrowingWord]
    let length: Int
    /// When the singing stops: the last word, the line's own end, or its start.
    let endMs: Int

    init(timeMs: Int, text: String, words: [LyricWord] = [], sungUntilMs: Int? = nil,
         backgroundEndMs: Int? = nil, timing: SweepLine? = nil) {
        self.timeMs = timeMs
        self.text = text
        self.words = words
        self.sungUntilMs = sungUntilMs
        self.timing = timing
        length = text.utf16Length
        var offset = 0
        wordSpans = words.map { word in
            let start = text.utf16Index(of: word.text, from: offset) ?? offset
            let end = start + word.text.utf16Length
            offset = end
            return start..<end
        }
        growingWords = words.enumerated().compactMap { index, word in
            word.canGrow ? GrowingWord(index: index, word: word) : nil
        }
        let lead = timing?.endMs ?? words.last?.endMs ?? sungUntilMs ?? timeMs
        endMs = max(lead, backgroundEndMs ?? lead)
    }

    convenience init(_ line: LyricLine) {
        self.init(timeMs: line.timeMs ?? 0, text: line.text.withoutParentheses,
                  words: line.words.map { $0.withoutParentheses }, sungUntilMs: line.sungUntilMs,
                  backgroundEndMs: line.background?.words.last?.endMs)
    }

    static func == (lhs: SweepLine, rhs: SweepLine) -> Bool {
        lhs === rhs || (lhs.timeMs == rhs.timeMs && lhs.text == rhs.text && lhs.words == rhs.words
            && lhs.sungUntilMs == rhs.sungUntilMs && lhs.endMs == rhs.endMs && lhs.timing == rhs.timing)
    }

    /// Word-synced voices sweep; a voice following another sweeps when that one does.
    var sweeps: Bool { timing?.sweeps ?? !words.isEmpty }

    /// How far the singing has got, as a fractional UTF-16 index into `text`. Inside a word it
    /// follows the word's own span; the space after a word fills over the pause before the next.
    func revealedChars(_ positionMs: Int) -> Float {
        if let source = timing {
            if source.length == 0 { return 0 }
            return clamp(source.revealedChars(positionMs) / Float(source.length), 0, 1) * Float(length)
        }
        if words.isEmpty { return positionMs >= timeMs ? Float(length) : 0 }
        for (index, word) in words.enumerated() {
            let span = wordSpans[index]
            if positionMs < word.startMs { return Float(span.lowerBound) }
            if positionMs < word.endMs {
                let through = Float(positionMs - word.startMs) / Float(max(word.endMs - word.startMs, 1))
                return Float(span.lowerBound) + through * Float(span.count)
            }
            if index + 1 < words.count, positionMs < words[index + 1].startMs {
                let gapEnd = wordSpans[index + 1].lowerBound
                let through = Float(positionMs - word.endMs) / Float(max(words[index + 1].startMs - word.endMs, 1))
                return Float(span.upperBound) + through * Float(gapEnd - span.upperBound)
            }
        }
        return Float(length)
    }

    /// Whether anything on the line is off the floor.
    func isLifted(_ positionMs: Int) -> Bool {
        guard let first = words.first, positionMs > first.startMs else { return false }
        return Float(positionMs) < Float(words[words.count - 1].endMs) + lyricRiseMs || isGrowing(positionMs)
    }

    /// How far word `index` has lifted, 0…1: up from its start and down from its end.
    func wordLift(_ index: Int, _ positionMs: Int) -> Float {
        guard words.indices.contains(index) else { return 0 }
        let word = words[index]
        let rising = clamp(Float(positionMs - word.startMs) / lyricRiseMs, 0, 1)
        let falling = clamp(1 - Float(positionMs - word.endMs) / lyricRiseMs, 0, 1)
        return lyricSmooth(min(rising, falling))
    }

    /// How much of a word's lift is left once it is past.
    func wordFall(_ index: Int, _ positionMs: Int) -> Float {
        guard words.indices.contains(index) else { return 0 }
        return lyricSmooth(clamp(1 - Float(positionMs - words[index].endMs) / lyricRiseMs, 0, 1))
    }

    func growingAt(_ index: Int) -> GrowingWord? { growingWords.first { $0.index == index } }

    func isGrowing(_ positionMs: Int) -> Bool {
        growingWords.contains { positionMs >= $0.startMs && positionMs <= $0.restsAtMs }
    }
}

/// A word held long enough to be animated a letter at a time: each letter swells up and
/// forward, holds, then settles back, starting a little after the one before it so the
/// movement travels along the word. Later letters of long words, and words only just held long
/// enough, move and light less.
struct GrowingWord: Hashable {
    let index: Int
    let startMs: Int
    let endMs: Int
    /// When the last letter has finished moving.
    let restsAtMs: Int
    let letterCount: Int

    private let scalePeak: [Float]
    private let shiftPeak: [Float]
    private let risePeak: [Float]
    private let bloomPeak: [Float]

    init(index: Int, word: LyricWord) {
        self.index = index
        startMs = word.startMs
        endMs = word.endMs
        let chars = word.text.utf16Length
        letterCount = chars

        let held = Float(max(endMs - startMs, 1))
        let ramp = clamp((held - Grow.rampMinMs) / (Grow.rampMaxMs - Grow.rampMinMs), 0, 1)
        let earned = ramp * ramp * ramp
        let decay = growDecayRate(length: chars, heldMs: held)
        let bloomPace = min(Grow.bloomPaceMax, held / Grow.bloomPaceMs)
        let bloomSpread: Float = chars <= 3 ? Grow.bloomShort : (chars >= 6 ? Grow.bloomLong : 1)
        let base = chars <= 3 ? Grow.baseShort : Grow.baseLong
        let liftPace = clamp(held / Grow.liftPaceMs, Grow.liftFloor, 1)

        var scale = [Float](repeating: 0, count: chars)
        var shift = scale, rise = scale, bloom = scale
        for i in 0..<chars {
            let place: Float = chars > 1 ? Float(i) / Float(chars - 1) : 0
            let reach = earned * (1 - place * decay)
            let peak = 1 + base + reach * Grow.scaleRange
            scale[i] = peak * Grow.scaleTrim
            bloom[i] = (Grow.bloomFloor + reach * Grow.bloomRange) * bloomPace * bloomSpread
            rise[i] = ((peak - 1) / Grow.scaleCeiling) * liftPace
            let centre = (Float(i) + 0.5) / Float(chars)
            shift[i] = (centre - 0.5) * 2 * (peak - 1) * Grow.shiftEm * Grow.scaleTrim
        }
        scalePeak = scale
        shiftPeak = shift
        risePeak = rise
        bloomPeak = bloom
        let last = Float(max(chars - 1, 0)) * Grow.stagger + Grow.span
        restsAtMs = startMs + Int(Double(held * last))
    }

    /// Where letter `charIndex` has got to: `rise` in multiples of the sung-word lift,
    /// `shift` in ems.
    func sample(_ charIndex: Int, _ positionMs: Int) -> CharGrowth {
        guard scalePeak.indices.contains(charIndex) else { return CharGrowth() }
        let span = Float(max(endMs - startMs, 1))
        let elapsed = Float(positionMs - startMs) - Float(charIndex) * span * Grow.stagger
        let phase = clamp(elapsed / (span * Grow.span), 0, 1)
        let peak = scalePeak[charIndex]
        if phase < Grow.phaseIn {
            let t = lyricSmooth(phase / Grow.phaseIn)
            return CharGrowth(scale: 1 + (peak - 1) * t, shift: shiftPeak[charIndex] * t,
                              rise: risePeak[charIndex] * t, bloom: bloomPeak[charIndex] * t)
        }
        if phase < Grow.phaseHold {
            return CharGrowth(scale: peak, shift: shiftPeak[charIndex], rise: risePeak[charIndex], bloom: bloomPeak[charIndex])
        }
        if phase < Grow.phaseOut {
            let t = lyricSmooth((phase - Grow.phaseHold) / (Grow.phaseOut - Grow.phaseHold))
            return CharGrowth(scale: peak + (1 - peak) * t, shift: shiftPeak[charIndex] * (1 - t),
                              rise: risePeak[charIndex] + (Grow.rest - risePeak[charIndex]) * t,
                              bloom: bloomPeak[charIndex] * (1 - t))
        }
        return CharGrowth(scale: 1, shift: 0, rise: Grow.rest, bloom: 0)
    }
}

/// Where one letter of a `GrowingWord` is.
struct CharGrowth: Hashable {
    var scale: Float = 1
    var shift: Float = 0
    var rise: Float = 0
    var bloom: Float = 0
}

extension LyricWord {
    /// Held long enough, and short enough, to animate letter by letter. Block scripts (Han,
    /// kana, Hangul), joined scripts (Hebrew, Arabic) and hyphenated words are left whole.
    var canGrow: Bool {
        let length = text.utf16Length
        if length == 0 || length > Grow.maxChars { return false }
        if text.contains("-") || text.utf16.contains(where: { unit in
            (0x4E00...0x9FFF).contains(unit) || (0x3040...0x30FF).contains(unit)
                || (0xAC00...0xD7AF).contains(unit) || (0x0590...0x08FF).contains(unit)
        }) { return false }
        let held = endMs - startMs
        switch length {
        case 1: return held >= Grow.minSoloMs
        case 2...3: return held >= Grow.minShortMs + (length - 2) * Grow.shortStepMs
        case 4: return held >= Grow.minFourMs
        default: return held >= Grow.minLongMs && held >= length * Grow.msPerChar
        }
    }
}

private func growDecayRate(length: Int, heldMs: Float) -> Float {
    let long = length > Grow.decayLongChars
    let quick = heldMs < Grow.decayQuickMs
    if !long && !quick { return 0 }
    var strength: Float = 0
    if long { strength += min(Float(length - Grow.decayLongChars) / 5, 1) * Grow.decayLong }
    if quick {
        let short = max(0, 1 - (heldMs - Grow.decayQuickFloorMs) / 400)
        strength += short * (length > 3 ? Grow.decayQuick : Grow.decayQuickTiny)
    }
    return min(strength, Grow.decayMax)
}

private enum Grow {
    static let maxChars = 7
    static let minSoloMs = 1_100
    static let minShortMs = 1_360
    static let shortStepMs = 140
    static let minFourMs = 1_050
    static let minLongMs = 900
    static let msPerChar = 200
    static let decayLongChars = 5
    static let decayQuickMs: Float = 1_200
    static let decayQuickFloorMs: Float = 800
    static let decayLong: Float = 0.4
    static let decayQuick: Float = 0.3
    static let decayQuickTiny: Float = 0.1
    static let decayMax: Float = 0.7
    static let stagger: Float = 0.09
    static let span: Float = 1.5
    static let phaseIn: Float = 0.25
    static let phaseHold: Float = 0.30
    static let phaseOut: Float = 0.75
    static let rest: Float = 1
    static let rampMinMs: Float = 400
    static let rampMaxMs: Float = 3_000
    static let baseShort: Float = 0.05
    static let baseLong: Float = 0.04
    static let scaleRange: Float = 0.08
    static let scaleCeiling: Float = 0.1
    static let scaleTrim: Float = 0.98
    static let shiftEm: Float = 25.0 / 34.0
    static let bloomFloor: Float = 0.35
    static let bloomRange: Float = 0.45
    static let bloomPaceMs: Float = 1_500
    static let bloomPaceMax: Float = 1.1
    static let bloomShort: Float = 0.85
    static let bloomLong: Float = 1.1
    static let liftPaceMs: Float = 2_000
    static let liftFloor: Float = 0.3
}

extension String {
    /// Lyrics are shown without their brackets: "(ooh)" reads as "ooh".
    var withoutParentheses: String {
        let stripped = String(filter { $0 != "(" && $0 != ")" })
        return stripped.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }
}

extension LyricWord {
    var withoutParentheses: LyricWord {
        var word = self
        word.text = String(text.filter { $0 != "(" && $0 != ")" })
        return word
    }
}
