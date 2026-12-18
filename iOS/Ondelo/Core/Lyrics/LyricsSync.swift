import AVFoundation
import Foundation
import os

private let syncLog = Logger(subsystem: "Sonora", category: "LyricsSync")

/// Automatic lyrics offset detection: the Swift twin of `sonora-core`'s `lyrics_sync` (Rust), same
/// algorithm and thresholds.
///
/// Lyrics from a database are usually timed against one release of a song, while the audio being
/// played may be another cut: a music video with an intro, a radio edit, an upload with silence at
/// the start. The words are right, but every line is early or late by the same amount. This finds
/// that amount from the audio:
///
/// 1. `vocalEnvelope`: how much singing there is, one value per 50 ms frame (energy between about
///    250 Hz and 4 kHz).
/// 2. `lyricsActivity`: the same curve as the lyrics expect it, high while a line is sung, with a
///    bump at each line start.
/// 3. `estimate`: slides one over the other and keeps the shift where they agree best, and only
///    calls it `accepted` when that shift clearly stands out.
///
/// The offset is "add this to every lyric timestamp".
enum LyricsSync {
    struct Estimate {
        var offsetMs: Int
        var score: Float
        var prominence: Float
        var accepted: Bool
    }

    struct LineSpan {
        var startMs: Int
        var endMs: Int?
        var words: Int
    }

    static let frameMs = 50
    static let maxShiftMs = 20_000
    static let minScore: Float = 0.15
    static let minProminence: Float = 4.0
    static let deadZoneMs = 120

    private static let rate = 16_000
    private static let maxSeconds = 300.0
    private static let msPerWord = 380

    // MARK: - Entry point

    /// How far `lines` sit from the audio in `file`, or nil when it can't say with confidence.
    static func offset(file: URL, lines: [LyricLine], durationSeconds: Double?, label: String) async -> Int? {
        let spans = spans(of: lines)
        guard spans.count >= 4, Set(spans.map(\.startMs)).count >= 4 else { return nil }
        return await Task.detached(priority: .utility) { () -> Int? in
            guard let mono = try? await decode(file, seconds: min(durationSeconds ?? maxSeconds, maxSeconds)),
                  mono.count >= rate * 20, !Task.isCancelled,
                  let result = estimate(envelope: vocalEnvelope(mono, sampleRate: rate), lines: spans) else { return nil }
            syncLog.info("\(label, privacy: .public): offset=\(result.offsetMs)ms score=\(result.score) prominence=\(result.prominence) accepted=\(result.accepted)")
            return result.accepted && result.offsetMs != 0 ? result.offsetMs : nil
        }.value
    }

    static func spans(of lines: [LyricLine]) -> [LineSpan] {
        lines.compactMap { line in
            guard !line.isGap, let start = line.timeMs, start >= 0 else { return nil }
            let words = line.words.isEmpty
                ? line.text.split(whereSeparator: \.isWhitespace).count
                : line.words.count
            return LineSpan(startMs: start, endMs: line.endMs, words: words)
        }
    }

    /// Mono Float32 at 16 kHz, the first `seconds` of the file.
    private static func decode(_ url: URL, seconds: Double) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds) * rate)
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { continue }
            let count = length / MemoryLayout<Float>.size
            pointer.withMemoryRebound(to: Float.self, capacity: count) { floats in
                samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: count))
            }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return samples
    }

    // MARK: - Audio side

    /// Second-order IIR filter, coefficients normalised by a0.
    private struct Biquad {
        var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

        init(b: [Double], a: [Double]) {
            b0 = Float(b[0] / a[0]); b1 = Float(b[1] / a[0]); b2 = Float(b[2] / a[0])
            a1 = Float(a[1] / a[0]); a2 = Float(a[2] / a[0])
        }

        static func highPass(_ cutoff: Double, rate: Double) -> Biquad {
            let (cos, alpha) = angle(cutoff, rate)
            let b0 = (1 + cos) / 2
            return Biquad(b: [b0, -(1 + cos), b0], a: [1 + alpha, -2 * cos, 1 - alpha])
        }

        static func lowPass(_ cutoff: Double, rate: Double) -> Biquad {
            let (cos, alpha) = angle(cutoff, rate)
            let b0 = (1 - cos) / 2
            return Biquad(b: [b0, 1 - cos, b0], a: [1 + alpha, -2 * cos, 1 - alpha])
        }

        private static func angle(_ cutoff: Double, _ rate: Double) -> (Double, Double) {
            let w = 2 * Double.pi * cutoff / rate
            return (Foundation.cos(w), Foundation.sin(w) / (2 * 0.5.squareRoot()))
        }

        mutating func run(_ x: Float) -> Float {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    /// Voice-band energy, one value per frame, roughly in decibels.
    static func vocalEnvelope(_ samples: [Float], sampleRate: Int) -> [Float] {
        guard !samples.isEmpty, sampleRate >= 8_000 else { return [] }
        let rate = Double(sampleRate)
        let upper = min(rate / 2 * 0.9, 4_000)
        // Two of each for a steeper slope: drums and bass below, cymbals above.
        var filters = [Biquad.highPass(250, rate: rate), Biquad.highPass(250, rate: rate),
                       Biquad.lowPass(upper, rate: rate), Biquad.lowPass(upper, rate: rate)]
        let hop = max(sampleRate * frameMs / 1000, 1)
        var out: [Float] = []
        out.reserveCapacity(samples.count / hop + 1)
        var sum = 0.0
        var count = 0
        for sample in samples {
            var v = sample
            for i in 0..<filters.count { v = filters[i].run(v) }
            sum += Double(v) * Double(v)
            count += 1
            if count == hop {
                out.append(compress(sum / Double(count)))
                sum = 0
                count = 0
            }
        }
        if count > hop / 2 { out.append(compress(sum / Double(count))) }
        return out
    }

    private static func compress(_ meanSquare: Double) -> Float {
        Float(max(10 * log10(meanSquare + 1e-9), -90))
    }

    // MARK: - Lyrics side

    /// 1 while a line is sung, plus a short bump at its start, one value per frame.
    static func lyricsActivity(_ lines: [LineSpan], frames: Int) -> [Float] {
        var curve = [Float](repeating: 0, count: frames)
        let sorted = lines.filter { $0.startMs >= 0 }.sorted { $0.startMs < $1.startMs }
        for (i, line) in sorted.enumerated() {
            let guessed = line.startMs + min(max(max(line.words, 1) * msPerWord, 800), 6_000)
            var end = line.endMs.flatMap { $0 > line.startMs ? $0 : nil } ?? guessed
            if i + 1 < sorted.count { end = min(end, max(sorted[i + 1].startMs, line.startMs + frameMs)) }
            let a = line.startMs / frameMs
            let b = (end + frameMs - 1) / frameMs
            if a < min(b, frames) {
                for t in a..<min(b, frames) { curve[t] = max(curve[t], 1) }
            }
            for k in 0..<4 where a + k < frames {
                curve[a + k] += 0.5 * (1 - Float(k) / 4)
            }
        }
        return curve
    }

    // MARK: - Matching

    /// Takes out the slow trend (moving average over about 4 s) and scales to unit variance.
    private static func detrendAndStandardise(_ env: [Float]) -> [Float] {
        let n = env.count
        guard n > 0 else { return [] }
        let radius = max(2_000 / frameMs, 1)
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + Double(env[i]) }
        var out = (0..<n).map { i -> Float in
            let lo = max(i - radius, 0)
            let hi = min(i + radius + 1, n)
            return Float(Double(env[i]) - (prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        standardise(&out)
        return out
    }

    private static func standardise(_ v: inout [Float]) {
        guard !v.isEmpty else { return }
        let mean = v.reduce(0.0) { $0 + Double($1) } / Double(v.count)
        let sd = (v.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(v.count)).squareRoot()
        for i in v.indices { v[i] = sd > 1e-9 ? Float((Double(v[i]) - mean) / sd) : 0 }
    }

    /// Pearson correlation of `audio[t]` with `lyrics[t - shift]` where both exist.
    private static func correlation(_ audio: [Float], _ lyrics: [Float], shift: Int) -> Float? {
        let start = max(shift, 0)
        let end = min(audio.count, lyrics.count + shift)
        let len = end - start
        guard len >= 10_000 / frameMs else { return nil }
        var sa = 0.0, sl = 0.0, saa = 0.0, sll = 0.0, sal = 0.0
        for t in start..<end {
            let a = Double(audio[t])
            let l = Double(lyrics[t - shift])
            sa += a; sl += l; saa += a * a; sll += l * l; sal += a * l
        }
        let k = Double(len)
        let cov = sal - sa * sl / k
        let va = saa - sa * sa / k
        let vl = sll - sl * sl / k
        guard va > 1e-12, vl > 1e-12 else { return nil }
        return Float(cov / (va * vl).squareRoot())
    }

    /// The shift that best lines the lyrics up with the singing in `envelope`, or nil when there is
    /// too little audio or too few timed lines to say anything.
    static func estimate(envelope: [Float], lines: [LineSpan]) -> Estimate? {
        guard envelope.count >= 20_000 / frameMs, lines.count >= 4 else { return nil }
        let audio = detrendAndStandardise(envelope)
        var lyrics = lyricsActivity(lines, frames: envelope.count)
        guard lyrics.contains(where: { $0 != 0 }) else { return nil }
        standardise(&lyrics)

        let maxShift = maxShiftMs / frameMs
        let shifts = Array(-maxShift...maxShift)
        let scores = shifts.map { correlation(audio, lyrics, shift: $0) }
        guard scores.compactMap({ $0 }).count >= 10 else { return nil }

        // Best score; the smaller shift wins a tie.
        var bestIndex = -1
        var best: Float = -.infinity
        for (i, score) in scores.enumerated() {
            guard let score else { continue }
            if score > best || (score == best && abs(shifts[i]) < abs(shifts[bestIndex])) {
                best = score
                bestIndex = i
            }
        }
        guard bestIndex >= 0 else { return nil }

        // How unusual the peak is next to the other shifts, leaving out its own neighbourhood.
        let guardFrames = 1_000 / frameMs
        let others = scores.enumerated().compactMap { abs($0.offset - bestIndex) > guardFrames ? $0.element : nil }
        var prominence: Float = 0
        if others.count >= 5 {
            let mean = others.reduce(0.0) { $0 + Double($1) } / Double(others.count)
            let sd = (others.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / Double(others.count)).squareRoot()
            prominence = sd > 1e-9 ? Float((Double(best) - mean) / sd) : 0
        }

        // Between frames, with a parabola through the peak and its neighbours.
        var refined = Double(shifts[bestIndex])
        if bestIndex > 0, bestIndex + 1 < scores.count, let l = scores[bestIndex - 1], let r = scores[bestIndex + 1] {
            let denom = Double(l) - 2 * Double(best) + Double(r)
            if abs(denom) > 1e-9 {
                let delta = 0.5 * (Double(l) - Double(r)) / denom
                if abs(delta) <= 1 { refined += delta }
            }
        }
        var offsetMs = Int((refined * Double(frameMs)).rounded())
        if abs(offsetMs) < deadZoneMs { offsetMs = 0 }
        return Estimate(offsetMs: offsetMs, score: best, prominence: prominence,
                        accepted: best >= minScore && prominence >= minProminence)
    }
}

// MARK: - Shifting

extension Array where Element == LyricLine {
    /// Every timestamp moved by `offsetMs`, none below zero.
    func shifted(by offsetMs: Int) -> [LyricLine] {
        guard offsetMs != 0 else { return self }
        func move(_ ms: Int) -> Int { Swift.max(ms + offsetMs, 0) }
        func move(_ words: [LyricWord]) -> [LyricWord] {
            words.map { word in
                var word = word
                word.startMs = move(word.startMs)
                word.endMs = move(word.endMs)
                word.syllables = word.syllables.map { syllable in
                    var syllable = syllable
                    syllable.startMs = move(syllable.startMs)
                    syllable.endMs = move(syllable.endMs)
                    return syllable
                }
                return word
            }
        }
        return map { line in
            var line = line
            line.timeMs = line.timeMs.map(move)
            line.sungUntilMs = line.sungUntilMs.map(move)
            line.words = move(line.words)
            if var background = line.background {
                background.words = move(background.words)
                line.background = background
            }
            return line
        }
    }
}
