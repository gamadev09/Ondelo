import Accelerate
import Foundation

/// The Open-Unmix HQ vocals network Android runs through ONNX Runtime
/// (`vocals_umxhq_int8.onnx`, MIT), evaluated here with Accelerate.
/// Weights come from `vocals_umx.bin`, packed from the same ONNX file by
/// `iOS/tools/convert_umx.py`, and are widened to Float once at load, so the
/// activations stay full precision where ONNX Runtime rounds them to 8 bits.
///
/// Input and output are magnitude spectrograms laid out `[2][2049][960]`
/// (channel, bin, frame), exactly the ONNX `[1, 2, 2049, 960]` tensor.
final class VocalModel: @unchecked Sendable {
    static let frames = 960
    static let bins = 2049
    private static let used = 1487        // bins the network looks at (~16 kHz)
    private static let width = 512
    private static let hidden = 256

    private struct Entry: Decodable {
        let dims: [Int]
        let type: String
        let offset: Int
        let scale: [Float]?
        let zero: [Float]?
    }

    private let inMean: [Float], inScale: [Float], outScale: [Float], outMean: [Float]
    private let fc1: [Float], fc2: [Float], fc3: [Float]
    private let bn: [(a: [Float], b: [Float])]          // batch norm folded to y = x·a + b
    private let lstmW: [[Float]], lstmR: [[Float]], lstmB: [[Float]]  // per layer, both directions

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 8, data.prefix(4) == Data("UMX1".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        let headerLength = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
        let header = try JSONDecoder().decode([String: Entry].self, from: data.subdata(in: 8..<(8 + headerLength)))
        let base = 8 + headerLength

        func tensor(_ name: String) throws -> [Float] {
            guard let entry = header[name] else { throw CocoaError(.fileReadCorruptFile) }
            let count = entry.dims.reduce(1, *)
            guard base + entry.offset + count * (entry.type == "f32" ? 4 : 1) <= data.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var out = [Float](repeating: 0, count: count)
            data.withUnsafeBytes { raw in
                let start = raw.baseAddress! + base + entry.offset
                if entry.type == "f32" {
                    _ = out.withUnsafeMutableBytes { memcpy($0.baseAddress!, start, count * 4) }
                    return
                }
                // Int8 with one scale per leading slice (LSTM directions) or one overall.
                let slices = entry.scale?.count ?? 1
                let per = count / slices
                let bytes = start.assumingMemoryBound(to: Int8.self)
                out.withUnsafeMutableBufferPointer { dst in
                    for slice in 0..<slices {
                        let d = dst.baseAddress! + slice * per
                        vDSP_vflt8(bytes + slice * per, 1, d, 1, vDSP_Length(per))
                        var shift = -(entry.zero?[slice] ?? 0)
                        var scale = entry.scale?[slice] ?? 1
                        vDSP_vsadd(d, 1, &shift, d, 1, vDSP_Length(per))
                        vDSP_vsmul(d, 1, &scale, d, 1, vDSP_Length(per))
                    }
                }
            }
            return out
        }

        inMean = try tensor("input_mean")
        inScale = try tensor("input_scale")
        outScale = try tensor("output_scale")
        outMean = try tensor("output_mean")
        fc1 = try tensor("fc1")
        fc2 = try tensor("fc2")
        fc3 = try tensor("fc3")
        bn = try (1...3).map { layer in
            let weight = try tensor("bn\(layer).weight"), bias = try tensor("bn\(layer).bias")
            let mean = try tensor("bn\(layer).running_mean"), variance = try tensor("bn\(layer).running_var")
            let a = (0..<weight.count).map { weight[$0] / (variance[$0] + 1e-5).squareRoot() }
            let b = (0..<weight.count).map { bias[$0] - mean[$0] * a[$0] }
            return (a, b)
        }
        lstmW = try (0..<3).map { try tensor("lstm\($0).W") }
        lstmR = try (0..<3).map { try tensor("lstm\($0).R") }
        // Input and recurrent biases always add up, so keep their sum per direction.
        lstmB = try (0..<3).map { layer in
            let b = try tensor("lstm\(layer).B")
            var sum = [Float](repeating: 0, count: 2048)
            for d in 0..<2 {
                for g in 0..<1024 { sum[d * 1024 + g] = b[d * 2048 + g] + b[d * 2048 + 1024 + g] }
            }
            return sum
        }
    }

    /// The vocal magnitude for a mixture magnitude, both `[2][2049][960]`.
    func run(_ mix: [Float]) -> [Float] {
        let T = Self.frames, B = Self.bins, U = Self.used, F = Self.width
        precondition(mix.count == 2 * B * T)

        // Frames as rows: the first 1487 bins of each channel, normalised.
        var x = [Float](repeating: 0, count: T * 2 * U)
        var rows = [Float](repeating: 0, count: T * U)
        mix.withUnsafeBufferPointer { m in
            for ch in 0..<2 {
                vDSP_mtrans(m.baseAddress! + ch * B * T, 1, &rows, 1, vDSP_Length(T), vDSP_Length(U))
                rows.withUnsafeMutableBufferPointer { r in
                    x.withUnsafeMutableBufferPointer { xs in
                        for t in 0..<T {
                            let src = r.baseAddress! + t * U
                            vDSP_vadd(src, 1, inMean, 1, src, 1, vDSP_Length(U))
                            vDSP_vmul(src, 1, inScale, 1, xs.baseAddress! + t * 2 * U + ch * U, 1, vDSP_Length(U))
                        }
                    }
                }
            }
        }

        // fc1 → bn1 → tanh
        var skip = matmul(x, fc1, T, 2 * U, F)
        affine(&skip, rows: T, bn[0])
        var n = Int32(skip.count)
        skip.withUnsafeMutableBufferPointer { vvtanhf($0.baseAddress!, $0.baseAddress!, &n) }

        // Three bidirectional LSTM layers, 256 units each way.
        var h = skip
        for layer in 0..<3 { h = lstm(h, layer: layer) }

        // [skip | lstm] → fc2 → bn2 → relu → fc3 → bn3
        var joined = [Float](repeating: 0, count: T * 2 * F)
        for t in 0..<T {
            joined.withUnsafeMutableBufferPointer { j in
                _ = skip.withUnsafeBufferPointer { memcpy(j.baseAddress! + t * 2 * F, $0.baseAddress! + t * F, F * 4) }
                _ = h.withUnsafeBufferPointer { memcpy(j.baseAddress! + t * 2 * F + F, $0.baseAddress! + t * F, F * 4) }
            }
        }
        var y = matmul(joined, fc2, T, 2 * F, F)
        affine(&y, rows: T, bn[1])
        var zero: Float = 0
        y.withUnsafeMutableBufferPointer { vDSP_vthr($0.baseAddress!, 1, &zero, $0.baseAddress!, 1, vDSP_Length($0.count)) }
        var z = matmul(y, fc3, T, F, 2 * B)
        affine(&z, rows: T, bn[2])

        // Rescale, relu, and use as a mask on the mixture, back in [2][2049][960].
        var out = [Float](repeating: 0, count: 2 * B * T)
        var column = [Float](repeating: 0, count: T * B)
        for ch in 0..<2 {
            z.withUnsafeMutableBufferPointer { zs in
                for t in 0..<T {
                    let row = zs.baseAddress! + t * 2 * B + ch * B
                    vDSP_vma(row, 1, outScale, 1, outMean, 1, row, 1, vDSP_Length(B))
                    vDSP_vthr(row, 1, &zero, row, 1, vDSP_Length(B))
                    memcpy(&column[t * B], row, B * 4)
                }
            }
            out.withUnsafeMutableBufferPointer { o in
                let dst = o.baseAddress! + ch * B * T
                vDSP_mtrans(column, 1, dst, 1, vDSP_Length(B), vDSP_Length(T))
                mix.withUnsafeBufferPointer { m in
                    vDSP_vmul(dst, 1, m.baseAddress! + ch * B * T, 1, dst, 1, vDSP_Length(B * T))
                }
            }
        }
        return out
    }

    // MARK: Layers

    private func lstm(_ input: [Float], layer: Int) -> [Float] {
        let T = Self.frames, H = Self.hidden, G = 4 * H, I = Self.width
        var out = [Float](repeating: 0, count: T * 2 * H)
        for d in 0..<2 {
            // Input contribution for every frame at once, plus both biases.
            var pre = lstmW[layer].withUnsafeBufferPointer { w in
                matmul(input, Array(w[(d * I * G)..<((d + 1) * I * G)]), T, I, G)
            }
            lstmB[layer].withUnsafeBufferPointer { b in
                pre.withUnsafeMutableBufferPointer { p in
                    for t in 0..<T {
                        vDSP_vadd(p.baseAddress! + t * G, 1, b.baseAddress! + d * G, 1, p.baseAddress! + t * G, 1, vDSP_Length(G))
                    }
                }
            }
            let recurrent = Array(lstmR[layer][(d * H * G)..<((d + 1) * H * G)])
            var state = [Float](repeating: 0, count: H)
            var cell = [Float](repeating: 0, count: H)
            var gates = [Float](repeating: 0, count: G)
            var squashed = [Float](repeating: 0, count: H)
            var one: Float = 1
            var minusOne: Float = -1
            var count = Int32(3 * H), hCount = Int32(H)
            state.withUnsafeMutableBufferPointer { sp in
            cell.withUnsafeMutableBufferPointer { cp in
            gates.withUnsafeMutableBufferPointer { gp in
            squashed.withUnsafeMutableBufferPointer { qp in
            pre.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
            recurrent.withUnsafeBufferPointer { r in
                let s = sp.baseAddress!, c = cp.baseAddress!, g = gp.baseAddress!, q = qp.baseAddress!
                for step in 0..<T {
                    let t = d == 0 ? step : T - 1 - step
                    vDSP_mmul(s, 1, r.baseAddress!, 1, g, 1, 1, vDSP_Length(G), vDSP_Length(H))
                    vDSP_vadd(g, 1, p.baseAddress! + t * G, 1, g, 1, vDSP_Length(G))
                    // ONNX gate order: input, output, forget, cell.
                    vDSP_vsmul(g, 1, &minusOne, g, 1, vDSP_Length(3 * H))
                    vvexpf(g, g, &count)
                    vDSP_vsadd(g, 1, &one, g, 1, vDSP_Length(3 * H))
                    vvrecf(g, g, &count)
                    vvtanhf(g + 3 * H, g + 3 * H, &hCount)
                    // cell = forget·cell + input·candidate; state = output·tanh(cell)
                    vDSP_vmul(c, 1, g + 2 * H, 1, c, 1, vDSP_Length(H))
                    vDSP_vma(g, 1, g + 3 * H, 1, c, 1, c, 1, vDSP_Length(H))
                    vvtanhf(q, c, &hCount)
                    vDSP_vmul(q, 1, g + H, 1, s, 1, vDSP_Length(H))
                    memcpy(o.baseAddress! + t * 2 * H + d * H, s, H * 4)
                }
            }}}}}}}
        }
        return out
    }

    /// Row-major `[m×k]·[k×n]`.
    private func matmul(_ a: [Float], _ b: [Float], _ m: Int, _ k: Int, _ n: Int) -> [Float] {
        var c = [Float](repeating: 0, count: m * n)
        vDSP_mmul(a, 1, b, 1, &c, 1, vDSP_Length(m), vDSP_Length(n), vDSP_Length(k))
        return c
    }

    private func affine(_ x: inout [Float], rows: Int, _ p: (a: [Float], b: [Float])) {
        let n = p.a.count
        x.withUnsafeMutableBufferPointer { xs in
            for r in 0..<rows {
                let row = xs.baseAddress! + r * n
                vDSP_vma(row, 1, p.a, 1, p.b, 1, row, 1, vDSP_Length(n))
            }
        }
    }
}
