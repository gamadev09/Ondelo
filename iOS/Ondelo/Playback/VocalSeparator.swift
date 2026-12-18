import Accelerate
import AVFoundation
import Foundation
import Observation

/// Sing mode (Android `VocalSeparationCoordinator`): splits the playing
/// track into vocals and instrumental on the device with Open-Unmix, then
/// plays the two stems together so the Vocals slider can turn the singer
/// down. Stems are kept for the last few tracks, so a second time is instant.
@MainActor
@Observable
final class VocalSeparator {
    static let shared = VocalSeparator()

    enum Phase: Equatable {
        case idle
        case working(Double)
        case active
        case failed(String)
    }

    /// The track [phase] is about.
    private(set) var trackId: String?
    private(set) var phase: Phase = .idle
    /// 0 is no vocals (Android starts there), 1 the original mix.
    var vocalGain: Double = 0 {
        didSet { PlayerController.shared.setVocalGain(Float(vocalGain)) }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    private static let keep = 8

    private let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("stems-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private init() {}

    func phase(for videoId: String) -> Phase { trackId == videoId ? phase : .idle }

    /// The mic button: separate (or use saved stems), cancel, or go back.
    func toggle(_ song: Song) {
        switch phase(for: song.videoId) {
        case .working:
            cancel()
        case .active:
            PlayerController.shared.dropStems()
            phase = .idle
        case .idle, .failed:
            start(song)
        }
    }

    /// A new track is playing: sing mode was for the last one.
    func trackChanged(_ videoId: String) {
        guard trackId != videoId else { return }
        cancel()
        trackId = nil
        phase = .idle
    }

    private func cancel() {
        task?.cancel()
        task = nil
        if case .working = phase { phase = .idle }
    }

    private func start(_ song: Song) {
        let id = song.videoId
        trackId = id
        let files = stemFiles(id)
        if FileManager.default.fileExists(atPath: files.vocals.path),
           FileManager.default.fileExists(atPath: files.inst.path) {
            activate(id, files)
            return
        }
        phase = .working(0)
        let duration = song.durationSeconds ?? (PlayerController.shared.duration > 0 ? PlayerController.shared.duration : nil)
        task = Task { [weak self] in
            guard let self else { return }
            var temporary: URL?
            do {
                var source = PlayerController.shared.currentFileURL ?? DownloadManager.shared.fileURL(for: song)
                if source == nil {
                    let url = self.folder.appendingPathComponent("\(id).source.m4a")
                    let stream = try await StreamResolver.shared.directStream(for: id, quality: .high)
                    try await ChunkedFetcher.download(stream, to: url) { [weak self] value in
                        Task { @MainActor in self?.report(id, value * 0.1) }
                    }
                    source = url
                    temporary = url
                }
                guard let source else { throw CocoaError(.fileNoSuchFile) }
                let offset = temporary == nil ? 0.0 : 0.1
                let progress: @Sendable (Double) -> Void = { [weak self] value in
                    Task { @MainActor in self?.report(id, offset + value * (1 - offset)) }
                }
                let model = Bundle.main.url(forResource: "vocals_umx", withExtension: "bin")
                guard let model else { throw CocoaError(.fileNoSuchFile) }
                let started = Date()
                try await Task.detached(priority: .userInitiated) {
                    try await StemSplitter.split(source, duration: duration, model: model, into: files, progress: progress)
                }.value
                playbackLog.info("vocals separated for \(id, privacy: .public) in \(Int(Date().timeIntervalSince(started)))s")
                if let temporary { try? FileManager.default.removeItem(at: temporary) }
                self.prune()
                guard !Task.isCancelled, self.trackId == id else { return }
                self.activate(id, files)
            } catch {
                if let temporary { try? FileManager.default.removeItem(at: temporary) }
                guard self.trackId == id else { return }
                if error is CancellationError || Task.isCancelled {
                    self.phase = .idle
                } else {
                    playbackLog.error("vocal separation failed: \(error.localizedDescription, privacy: .public)")
                    self.phase = .failed("Couldn't separate the vocals.")
                }
            }
            self.task = nil
        }
    }

    private func report(_ id: String, _ value: Double) {
        guard trackId == id, case .working = phase else { return }
        phase = .working(min(max(value, 0), 0.99))
    }

    private func activate(_ id: String, _ files: (inst: URL, vocals: URL)) {
        guard PlayerController.shared.currentSong?.videoId == id else { phase = .idle; return }
        if PlayerController.shared.useStems(instrumental: files.inst, vocals: files.vocals, vocalGain: Float(vocalGain)) {
            phase = .active
        } else {
            phase = .failed("Sing mode needs the song saved on this \(DeviceName.short) first.")
        }
    }

    // MARK: Cache

    private func stemFiles(_ id: String) -> (inst: URL, vocals: URL) {
        let safe = id.replacingOccurrences(of: "/", with: "_")
        return (folder.appendingPathComponent("\(safe).inst.m4a"), folder.appendingPathComponent("\(safe).vocals.m4a"))
    }

    /// Keeps the stems of the most recent tracks only.
    private func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let vocals = files.filter { $0.lastPathComponent.hasSuffix(".vocals.m4a") }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
                return a > b
            }
        for old in vocals.dropFirst(Self.keep) {
            try? FileManager.default.removeItem(at: old)
            let inst = old.deletingLastPathComponent()
                .appendingPathComponent(old.lastPathComponent.replacingOccurrences(of: ".vocals.m4a", with: ".inst.m4a"))
            try? FileManager.default.removeItem(at: inst)
        }
    }
}

/// The separation itself (Android `VocalSeparationEngine` + `StftProcessor`):
/// 44.1 kHz stereo in overlapping ~22 s windows, a 4096-point STFT with a
/// 1024 hop, the network's vocal estimate as a soft mask, and the inverse
/// STFT. The instrumental is the input minus the vocals, so the two always
/// add back up to the original.
enum StemSplitter {
    static let rate = 44_100.0
    static let nFFT = 4096
    static let hop = 1024
    static let bins = nFFT / 2 + 1
    static let window = (VocalModel.frames - 1) * hop                          // 982 016 samples
    static let step = window - Int((Double(window) * 0.25).rounded()) / hop * hop  // 25 % overlap

    static func split(_ source: URL, duration: Double?, model modelURL: URL, into files: (inst: URL, vocals: URL),
                      progress: @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let assetSeconds = try await asset.load(.duration).seconds
        let seconds = [assetSeconds, duration ?? .infinity].filter { $0.isFinite && $0 > 0 }.min() ?? 0
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        let model = try VocalModel(url: modelURL)
        let stft = STFT()
        let partial = (files.inst.deletingPathExtension().appendingPathExtension("part.m4a"),
                       files.vocals.deletingPathExtension().appendingPathExtension("part.m4a"))
        let total = max(seconds * rate, 1)
        var written = 0
        do {
            let instOut = try StemWriter(partial.0)
            let vocalOut = try StemWriter(partial.1)
            var left: [Float] = [], right: [Float] = []
            var finished = false
            var tail: (vl: [Float], vr: [Float], il: [Float], ir: [Float])?

            while true {
                // Fill one window (or what's left).
                while !finished, left.count < window {
                    try Task.checkCancellation()
                    guard let buffer = output.copyNextSampleBuffer() else { finished = true; break }
                    append(buffer, &left, &right)
                }
                if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
                let count = min(window, left.count)
                if count == 0 { break }
                let last = finished && left.count <= window

                var parts = try stft.separate(Array(left[0..<count]), Array(right[0..<count]), model: model)
                if let previous = tail {
                    let blend = min(previous.vl.count, count)
                    let denominator = Float(max(blend - 1, 1))
                    for i in 0..<blend {
                        let a = Float(i) / denominator, b = 1 - a
                        parts.vl[i] = previous.vl[i] * b + parts.vl[i] * a
                        parts.vr[i] = previous.vr[i] * b + parts.vr[i] * a
                        parts.il[i] = previous.il[i] * b + parts.il[i] * a
                        parts.ir[i] = previous.ir[i] * b + parts.ir[i] * a
                    }
                }
                let emit = last ? count : min(step, count)
                try vocalOut.write(parts.vl, parts.vr, count: emit)
                try instOut.write(parts.il, parts.ir, count: emit)
                written += emit
                progress(min(Double(written) / total, 0.99))
                if last { break }
                tail = (Array(parts.vl[emit..<count]), Array(parts.vr[emit..<count]),
                        Array(parts.il[emit..<count]), Array(parts.ir[emit..<count]))
                left.removeFirst(emit)
                right.removeFirst(emit)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial.0)
            try? FileManager.default.removeItem(at: partial.1)
            throw error
        }
        // The writers are gone (and their files finished) once the do block ends.
        for (from, to) in [(partial.0, files.inst), (partial.1, files.vocals)] {
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: from, to: to)
        }
        progress(1)
    }

    private static func append(_ buffer: CMSampleBuffer, _ left: inout [Float], _ right: inout [Float]) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { return }
        let frames = length / MemoryLayout<Float>.size / 2
        pointer.withMemoryRebound(to: Float.self, capacity: frames * 2) { samples in
            let start = left.count
            left.append(contentsOf: repeatElement(0, count: frames))
            right.append(contentsOf: repeatElement(0, count: frames))
            left.withUnsafeMutableBufferPointer { l in
                cblas_scopy_compat(frames, samples, 2, l.baseAddress! + start)
            }
            right.withUnsafeMutableBufferPointer { r in
                cblas_scopy_compat(frames, samples + 1, 2, r.baseAddress! + start)
            }
        }
    }

    /// Strided copy (de-interleave) without the deprecated CBLAS names.
    private static func cblas_scopy_compat(_ n: Int, _ x: UnsafePointer<Float>, _ stride: Int, _ y: UnsafeMutablePointer<Float>) {
        var zero: Float = 0
        vDSP_vsadd(x, vDSP_Stride(stride), &zero, y, 1, vDSP_Length(n))
    }
}

/// Centered STFT with reflect padding and a periodic Hann window, and the
/// masked inverse with squared-window normalisation (Android `StftProcessor`).
private final class STFT {
    private let n = StemSplitter.nFFT
    private let hop = StemSplitter.hop
    private let bins = StemSplitter.bins
    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup
    private let hann: [Float]

    init() {
        forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(StemSplitter.nFFT), .FORWARD)!
        inverse = vDSP_DFT_zop_CreateSetup(forward, vDSP_Length(StemSplitter.nFFT), .INVERSE)!
        hann = (0..<StemSplitter.nFFT).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(StemSplitter.nFFT)) }
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// Vocals and instrumental for one window of up to 960 frames.
    func separate(_ left: [Float], _ right: [Float], model: VocalModel) throws
        -> (vl: [Float], vr: [Float], il: [Float], ir: [Float]) {
        let T = VocalModel.frames
        let count = left.count
        let active = min(T, count / hop + 1)
        let half = n / 2
        var re = [Float](repeating: 0, count: 2 * bins * T)
        var im = re
        var mag = re
        var inRe = [Float](repeating: 0, count: n), inIm = inRe, outRe = inRe, outIm = inRe
        var zero: Float = 0

        for (ch, source) in [left, right].enumerated() {
            let base = ch * bins * T
            for t in 0..<active {
                let start = t * hop - half
                if start >= 0, start + n <= count {
                    source.withUnsafeBufferPointer { src in
                        vDSP_vmul(src.baseAddress! + start, 1, hann, 1, &inRe, 1, vDSP_Length(n))
                    }
                } else {
                    for i in 0..<n { inRe[i] = source[Self.reflect(start + i, count)] * hann[i] }
                }
                vDSP_DFT_Execute(forward, inRe, inIm, &outRe, &outIm)
                // Bins go down a column: stride T in the [bin][frame] layout.
                re.withUnsafeMutableBufferPointer { r in
                    vDSP_vsadd(outRe, 1, &zero, r.baseAddress! + base + t, vDSP_Stride(T), vDSP_Length(bins))
                }
                im.withUnsafeMutableBufferPointer { r in
                    vDSP_vsadd(outIm, 1, &zero, r.baseAddress! + base + t, vDSP_Stride(T), vDSP_Length(bins))
                }
                outRe.withUnsafeMutableBufferPointer { r in
                    outIm.withUnsafeMutableBufferPointer { i in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                        mag.withUnsafeMutableBufferPointer { m in
                            vDSP_zvabs(&split, 1, m.baseAddress! + base + t, vDSP_Stride(T), vDSP_Length(bins))
                        }
                    }
                }
            }
        }
        try Task.checkCancellation()
        let vocal = model.run(mag)
        try Task.checkCancellation()

        // Soft mask: vocal / mix, clamped to [0, 1], zero where the mix is silent.
        var mask = [Float](repeating: 0, count: mag.count)
        var epsilon: Float = 1e-7, low: Float = 0, high: Float = 1
        var denominator = mag
        vDSP_vsadd(mag, 1, &epsilon, &denominator, 1, vDSP_Length(mag.count))
        vDSP_vdiv(denominator, 1, vocal, 1, &mask, 1, vDSP_Length(mag.count))
        vDSP_vclip(mask, 1, &low, &high, &mask, 1, vDSP_Length(mask.count))
        for i in mask.indices where !(mag[i] > 1e-7) || !mask[i].isFinite { mask[i] = 0 }
        vDSP_vmul(re, 1, mask, 1, &re, 1, vDSP_Length(re.count))
        vDSP_vmul(im, 1, mask, 1, &im, 1, vDSP_Length(im.count))

        var windowScaled = hann
        var inverseN = 1 / Float(n)
        vDSP_vsmul(hann, 1, &inverseN, &windowScaled, 1, vDSP_Length(n))
        var windowSquared = hann
        vDSP_vsq(hann, 1, &windowSquared, 1, vDSP_Length(n))

        var vocals = [[Float]](repeating: [Float](repeating: 0, count: count), count: 2)
        var norm = [Float](repeating: 0, count: count)
        for ch in 0..<2 {
            vDSP_vclr(&norm, 1, vDSP_Length(count))
            let base = ch * bins * T
            for t in 0..<active {
                re.withUnsafeBufferPointer { r in
                    vDSP_vsadd(r.baseAddress! + base + t, vDSP_Stride(T), &zero, &inRe, 1, vDSP_Length(bins))
                }
                im.withUnsafeBufferPointer { r in
                    vDSP_vsadd(r.baseAddress! + base + t, vDSP_Stride(T), &zero, &inIm, 1, vDSP_Length(bins))
                }
                // Conjugate symmetry for a real signal.
                for b in 1..<half {
                    inRe[n - b] = inRe[b]
                    inIm[n - b] = -inIm[b]
                }
                vDSP_DFT_Execute(inverse, inRe, inIm, &outRe, &outIm)
                let start = t * hop - half
                let from = max(0, -start), to = min(n, count - start)
                guard to > from else { continue }
                let length = vDSP_Length(to - from)
                vocals[ch].withUnsafeMutableBufferPointer { v in
                    let dst = v.baseAddress! + start + from
                    vDSP_vma(outRe.withUnsafeBufferPointer { $0.baseAddress! + from }, 1,
                             windowScaled.withUnsafeBufferPointer { $0.baseAddress! + from }, 1, dst, 1, dst, 1, length)
                }
                norm.withUnsafeMutableBufferPointer { w in
                    let dst = w.baseAddress! + start + from
                    vDSP_vadd(dst, 1, windowSquared.withUnsafeBufferPointer { $0.baseAddress! + from }, 1, dst, 1, length)
                }
            }
            for i in 0..<count {
                let value = norm[i] > 1e-8 ? vocals[ch][i] / norm[i] : 0
                vocals[ch][i] = value.isFinite ? value : 0
            }
        }
        var il = left, ir = right
        vDSP_vsub(vocals[0], 1, left, 1, &il, 1, vDSP_Length(count))
        vDSP_vsub(vocals[1], 1, right, 1, &ir, 1, vDSP_Length(count))
        return (vocals[0], vocals[1], il, ir)
    }

    /// `torch.stft(center: true, pad_mode: "reflect")` indexing.
    private static func reflect(_ index: Int, _ length: Int) -> Int {
        guard length > 1 else { return 0 }
        var i = index
        while i < 0 || i >= length { i = i < 0 ? -i : 2 * length - 2 - i }
        return i
    }
}

/// A stereo 44.1 kHz AAC file written in pieces.
private final class StemWriter {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    init(_ url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: StemSplitter.rate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 256_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw CocoaError(.fileWriteUnknown)
        }
        self.buffer = buffer
    }

    func write(_ left: [Float], _ right: [Float], count: Int) throws {
        var offset = 0
        while offset < count {
            let frames = min(Int(buffer.frameCapacity), count - offset)
            guard let channels = buffer.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
            for i in 0..<frames {
                channels[0][i] = min(max(left[offset + i], -1), 1)
                channels[1][i] = min(max(right[offset + i], -1), 1)
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            try file.write(from: buffer)
            offset += frames
        }
    }
}
