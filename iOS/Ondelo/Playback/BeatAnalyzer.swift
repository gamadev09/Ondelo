import Accelerate
import AVFoundation

/// A steady beat: every beat is `first + n * interval` seconds into the file.
struct BeatGrid: Equatable, Sendable {
    /// About 40 ms ahead of the hit itself, the same for every song, so a song
    /// started on a beat keeps the whole of it.
    var first: Double
    var interval: Double
    /// How clearly the music follows the grid, 0–1.
    var confidence: Double
    /// Which of the first four beats opens a bar (a guess from the bass).
    var barOffset: Int

    var bpm: Double { 60 / interval }

    /// The first bar line at or after [time].
    func bar(atOrAfter time: Double) -> Double { bar(time) { $0.rounded(.up) } }
    func bar(atOrBefore time: Double) -> Double { bar(time) { $0.rounded(.down) } }

    private func bar(_ time: Double, round: (Double) -> Double) -> Double {
        let start = first + Double(barOffset) * interval
        let length = interval * 4
        // A hair of tolerance, so a time that is a bar line counts as one.
        return start + round((time - start) / length + (round(0.5) > 0.5 ? -1e-6 : 1e-6)) * length
    }
}

/// The beat where a song is mixed in, and where it's mixed out. Kept apart:
/// one grid rarely holds over a whole recording.
struct TrackRhythm: Sendable {
    var head: BeatGrid?
    var tail: BeatGrid?
}

/// A beat-matched join: where each song is, and for how long both play.
struct BeatMix: Equatable, Sendable {
    /// Where in the outgoing song the incoming one comes in.
    var outStart: Double
    var inStart: Double
    /// The incoming song's speed while both play.
    var rate: Double
    /// Length of one outgoing beat, and how many the blend lasts.
    var beat: Double
    var beats: Int

    var seconds: Double { beat * Double(beats) }

    /// How far a song may be slowed or sped up to match (the Kotlin planner's window).
    static let rates = 0.9...1.25
    static let minConfidence = 0.45

    /// nil when either beat isn't clear, or the tempos are too far apart: then it's a plain fade.
    static func plan(out: BeatGrid?, end: Double, into: BeatGrid?, start: Double) -> BeatMix? {
        guard let out, let into, out.confidence >= minConfidence, into.confidence >= minConfidence else { return nil }
        // Count the incoming song in half or double time if that's closer.
        let rate = [0.5, 1, 2].map { into.interval * $0 / out.interval }.min { abs(log($0)) < abs(log($1)) }!
        guard rates.contains(rate) else { return nil }
        for beats in [32, 16, 8] where (3.5...16).contains(Double(beats) * out.interval) {
            let outStart = out.bar(atOrBefore: end - Double(beats) * out.interval)
            guard outStart > 0 else { continue }
            return BeatMix(outStart: outStart, inStart: max(into.bar(atOrAfter: start), 0), rate: rate,
                           beat: out.interval, beats: beats)
        }
        return nil
    }
}

/// Finds the beat near the start and end of a file: onset strength from a
/// short-time spectrum, its period by autocorrelation, then an exact period
/// and phase from how well a train of pulses fits. Music whose beat wanders
/// scores low and is left to a plain crossfade.
enum BeatAnalyzer {
    private static let frameRate = 100.0

    static func analyze(_ url: URL, start: Double, end: Double) -> TrackRhythm {
        guard end - start > 40 else { return TrackRhythm() }
        return TrackRhythm(head: grid(in: url, from: start, to: min(start + 45, end)),
                           tail: grid(in: url, from: max(end - 60, start), to: end))
    }

    static func grid(in url: URL, from start: Double, to end: Double) -> BeatGrid? {
        guard let (all, low) = onsets(in: url, from: start, to: end), all.count > 1500 else { return nil }
        return fit(all, low: low).map { grid in
            var grid = grid
            grid.first += start
            return grid
        }
    }

    // MARK: Onsets

    /// How much louder the spectrum gets, 100 times a second: all of it, and the bass alone.
    private static func onsets(in url: URL, from start: Double, to end: Double) -> ([Float], [Float])? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let hop = Int((rate / frameRate).rounded())
        let size = 2048
        let half = size / 2
        let frames = AVAudioFrameCount(max(min(end * rate, Double(file.length)) - start * rate, 0))
        guard frames > size, abs(Double(hop) * frameRate - rate) < 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        file.framePosition = AVAudioFramePosition(start * rate)
        guard (try? file.read(into: buffer, frameCount: frames)) != nil, let data = buffer.floatChannelData else { return nil }
        let length = Int(buffer.frameLength)
        var mono = [Float](UnsafeBufferPointer(start: data[0], count: length))
        if buffer.format.channelCount > 1 {
            mono = vDSP.multiply(0.5, vDSP.add(mono, UnsafeBufferPointer(start: data[1], count: length)))
        }

        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        let top = min(Int(9000 / rate * Double(size)), half)
        let bass = max(Int(150 / rate * Double(size)), 3)
        var real = [Float](repeating: 0, count: half), imag = real
        var last = [Float](repeating: 0, count: top)
        var all: [Float] = [], low: [Float] = []
        var at = 0
        while at + size <= length {
            let frame = vDSP.multiply(window, mono[at..<(at + size)])
            var level = [Float](repeating: 0, count: half)
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    frame.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    fft.forward(input: split, output: &split)
                    vDSP.absolute(split, result: &level)
                }
            }
            let now = vForce.log1p(vDSP.multiply(0.5, level[0..<top]))
            let rise = vDSP.threshold(vDSP.subtract(now, last), to: 0, with: .zeroFill)
            if at > 0 {
                all.append(vDSP.sum(rise))
                low.append(vDSP.sum(rise[0..<bass]))
            }
            last = now
            at += hop
        }
        return (all, low)
    }

    // MARK: Fitting

    static func fit(_ raw: [Float], low: [Float]) -> BeatGrid? {
        // Take away the local average, so loud passages don't outvote quiet ones.
        let flux = flattened(raw)
        let energy = vDSP.meanSquare(flux)
        guard energy > 0 else { return nil }

        func correlation(_ lag: Int) -> Float {
            guard lag < flux.count / 2 else { return 0 }
            return vDSP.dot(flux[0..<(flux.count - lag)], flux[lag...]) / Float(flux.count - lag) / energy
        }
        var best = (score: -Float.infinity, lag: 0)
        for lag in 33...88 {  // 180 down to 68 bpm
            let octaves = log2(60 * frameRate / Double(lag) / 120)
            let score = (correlation(lag) + 0.5 * correlation(lag * 2) + 0.5 * correlation(lag * 4)) * Float(exp(-octaves * octaves * 0.7))
            if score > best.score { best = (score, lag) }
        }
        guard best.score > 0 else { return nil }

        // Whole frames drift over a minute; find the exact period by how strongly the onsets pulse at it.
        let rough = Double(best.lag) / frameRate
        let span = Double(flux.count) / frameRate
        let step = rough * 0.004 / (span / rough)
        var interval = rough, strongest = 0.0
        for n in Int(-0.02 * rough / step)...Int(0.02 * rough / step) {
            let candidate = rough + Double(n) * step
            let strength = (1...4).reduce(0.0) { $0 + pulse(flux[...], every: candidate / Double($1)) }
            if strength > strongest { (strongest, interval) = (strength, candidate) }
        }

        var (phase, onBeat) = bestPhase(flux, interval: interval, frames: 0..<flux.count)
        // Beats just as strong halfway between mean it was counted at half speed.
        if interval > 0.6 {
            let double = bestPhase(flux, interval: interval / 2, frames: 0..<flux.count)
            if double.strength > onBeat * 0.9 {
                interval /= 2
                (phase, onBeat) = double
            }
        }
        // The same grid has to fit the two halves by themselves, or the tempo isn't steady.
        let middle = flux.count / 2
        var drift = 0.0
        for part in [0..<middle, middle..<flux.count] {
            let off = abs(bestPhase(flux, interval: interval, frames: part).phase - phase) / interval
            drift = max(drift, min(off, 1 - off))
        }
        let contrast = Double(onBeat) / Double(energy.squareRoot())
        let confidence = min(max((contrast - 0.4) / 1.6, 0), 1) * min(max(1 - (drift - 0.04) / 0.08, 0), 1)

        let bass = flattened(low)
        let beats = Int((span - phase) / interval)
        let bars = (0..<4).map { offset in
            stride(from: offset, to: beats, by: 4).reduce(Float(0)) { $0 + value(bass, at: phase + Double($1) * interval) }
        }
        return BeatGrid(first: phase, interval: interval, confidence: confidence, barOffset: bars.firstIndex(of: bars.max()!)!)
    }

    private static func flattened(_ values: [Float]) -> [Float] {
        let reach = 50
        var sums = [Float](repeating: 0, count: values.count + 1)
        for (i, v) in values.enumerated() { sums[i + 1] = sums[i] + v }
        return values.indices.map { i in
            let a = max(i - reach, 0), b = min(i + reach, values.count)
            return values[i] - (sums[b] - sums[a]) / Float(b - a)
        }
    }

    /// Strength of the flux at one period.
    private static func pulse(_ flux: ArraySlice<Float>, every period: Double) -> Double {
        let turn = -2 * Double.pi / (period * frameRate)
        let (stepR, stepI) = (cos(turn), sin(turn))
        var (r, i) = (1.0, 0.0), sumR = 0.0, sumI = 0.0
        for v in flux {
            sumR += Double(v) * r
            sumI += Double(v) * i
            (r, i) = (r * stepR - i * stepI, r * stepI + i * stepR)
        }
        return (sumR * sumR + sumI * sumI).squareRoot()
    }

    private static func value(_ flux: [Float], at time: Double) -> Float {
        let x = time * frameRate
        let i = Int(x)
        guard i >= 0, i + 1 < flux.count else { return 0 }
        let f = Float(x - Double(i))
        return flux[i] * (1 - f) + flux[i + 1] * f
    }

    /// Where the pulses should sit within one period, and the average onset under them.
    private static func bestPhase(_ flux: [Float], interval: Double, frames: Range<Int>) -> (phase: Double, strength: Float) {
        let from = Int((Double(frames.lowerBound) / frameRate / interval).rounded(.up))
        let to = Int(Double(frames.upperBound) / frameRate / interval) - 1
        guard to > from else { return (0, 0) }
        var scores = [Float](repeating: 0, count: 200)
        for n in scores.indices {
            let phase = interval * Double(n) / Double(scores.count)
            for beat in from..<to { scores[n] += value(flux, at: phase + Double(beat) * interval) }
        }
        let peak = scores.firstIndex(of: scores.max()!)!
        return (interval * Double(peak) / Double(scores.count), scores[peak] / Float(to - from))
    }
}
