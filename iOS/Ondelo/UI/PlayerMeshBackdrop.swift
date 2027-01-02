import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// The Now Playing backdrop, ported from BitChord-iOS (github.com/maanya145/BitChord-iOS, GPL-3.0
// like Sonora): Theming/ArtworkMesh.swift and NowPlaying/PlayerBackdrop.swift + PlayerMeshFade.swift.
//
// No quantiser: the sleeve is averaged into a 6×6 grid of means, flipped so its bottom edge sits
// against the seam (where the artwork stops on screen), and every row below that is rotated
// sideways so nothing lines up with the cover above it. The grid is smoothly resampled to 32×32 and
// stretched over the screen, then lightly blurred. The cover's own colours, in roughly its own
// proportions: a mostly black sleeve leaves a mostly black screen.

struct ArtworkMesh: Equatable, Sendable {
    static let gridSize = 6
    static let textureSize = 32
    static let decodePixels = 120

    let id: String
    /// The whole resampled grid, and its first row (the seam row) on its own.
    let texture: CGImage
    let seamRow: CGImage

    init?(image: UIImage, id: String) {
        guard let pixels = Self.pixels(of: image) else { return nil }
        let (width, height, rgba) = pixels
        let cols = min(Self.gridSize, width), rows = min(Self.gridSize, height)
        var sums = [SIMD3<Int>](repeating: .zero, count: rows * cols)
        var counts = [Int](repeating: 0, count: rows * cols)
        for y in 0..<height {
            // Flipped as it is read: the bottom of the sleeve becomes row 0.
            let rowBase = ((height - 1 - y) * rows / height) * cols
            for x in 0..<width {
                let cell = rowBase + x * cols / width
                let i = (y * width + x) * 4
                sums[cell] &+= SIMD3(Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
                counts[cell] += 1
            }
        }
        let grid = (0..<rows * cols).map { cell -> SIMD3<Float> in
            let n = Float(max(counts[cell], 1))
            return Self.lifted(SIMD3(Float(sums[cell].x), Float(sums[cell].y), Float(sums[cell].z)) / (n * 255))
        }
        self.init(grid: grid, cols: cols, rows: rows, id: id, seed: id)
    }

    init?(grid: [SIMD3<Float>], cols: Int, rows: Int, id: String, seed: String) {
        guard cols > 0, rows > 0, grid.count == cols * rows else { return nil }
        let arranged = Self.rotatedBelowSeam(grid, cols: cols, rows: rows, seed: seed)
        let size = Self.textureSize
        let resampled = Self.resampled(arranged, cols: cols, rows: rows, size: size)
        guard let texture = Self.image(resampled, width: size, height: size),
              let seamRow = Self.image(Array(resampled[0..<size]), width: size, height: 1) else { return nil }
        self.id = id
        self.texture = texture
        self.seamRow = seamRow
    }

    /// Extracts a 6×6 lifted RGB grid directly from a BGRA video frame with minimal CPU work.
    /// Locks and unlocks `pixelBuffer` synchronously so the buffer never crosses threads.
    static func sampleGrid(from pixelBuffer: CVPixelBuffer) -> (grid: [SIMD3<Float>], cols: Int, rows: Int)? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let cols = min(gridSize, width)
        let rows = min(gridSize, height)
        let stepX = max(width / 60, 1)
        let stepY = max(height / 60, 1)
        var sums = [SIMD3<Int>](repeating: .zero, count: rows * cols)
        var counts = [Int](repeating: 0, count: rows * cols)

        let raw = base.assumingMemoryBound(to: UInt8.self)
        var y = 0
        while y < height {
            let rowPtr = raw + y * bytesPerRow
            let rowBase = ((height - 1 - y) * rows / height) * cols
            var x = 0
            while x < width {
                let px = x * 4
                let cell = rowBase + x * cols / width
                // Video output is kCVPixelFormatType_32BGRA.
                sums[cell] &+= SIMD3(Int(rowPtr[px + 2]), Int(rowPtr[px + 1]), Int(rowPtr[px]))
                counts[cell] += 1
                x += stepX
            }
            y += stepY
        }

        let grid = (0..<rows * cols).map { cell -> SIMD3<Float> in
            let n = Float(max(counts[cell], 1))
            return lifted(SIMD3(Float(sums[cell].x), Float(sums[cell].y), Float(sums[cell].z)) / (n * 255))
        }
        return (grid, cols, rows)
    }

    static func == (lhs: ArtworkMesh, rhs: ArtworkMesh) -> Bool { lhs.id == rhs.id }

    private static func pixels(of image: UIImage) -> (Int, Int, [UInt8])? {
        guard let cg = image.cgImage else { return nil }
        let scale = Double(decodePixels) / Double(max(cg.width, cg.height))
        let width = max(Int((Double(cg.width) * scale).rounded()), 1)
        let height = max(Int((Double(cg.height) * scale).rounded()), 1)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (width, height, data) : nil
    }

    /// Averaging greys a block, so saturation is nudged back up (×1.12); lightness is only
    /// floored off pure black, so the blur has an edge to find.
    private static func lifted(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        var (h, s, l) = hsl(rgb)
        s = min(s * 1.12, 1)
        l = max(l, 0.045)
        return fromHSL(h, s, l)
    }

    /// Every row but the seam row rotated sideways by one amount, mirrored half the time. A cyclic
    /// shift keeps each cell's neighbours, so the gradients between them survive.
    private static func rotatedBelowSeam(_ grid: [SIMD3<Float>], cols: Int, rows: Int, seed: String) -> [SIMD3<Float>] {
        guard rows > 1 else { return grid }
        var hash: UInt64 = 1469598103934665603
        for unit in seed.utf8 { hash = (hash ^ UInt64(unit)) &* 1099511628211 }
        let mirror = hash & 1 == 1
        let shift = Int((hash >> 8) % UInt64(cols))
        var out = grid
        for row in 1..<rows {
            for x in 0..<cols {
                let src = mirror ? cols - 1 - x : x
                out[row * cols + x] = grid[row * cols + (src + shift) % cols]
            }
        }
        return out
    }

    /// Smoothstep between cell centres, held flat past the outermost ones.
    private static func resampled(_ grid: [SIMD3<Float>], cols: Int, rows: Int, size: Int) -> [SIMD3<Float>] {
        func smooth(_ t: Float) -> Float { let x = min(max(t, 0), 1); return x * x * (3 - 2 * x) }
        var out = [SIMD3<Float>](repeating: .zero, count: size * size)
        for ty in 0..<size {
            let fy = (Float(ty) + 0.5) / Float(size) * Float(rows) - 0.5
            let y0 = min(max(Int(fy.rounded(.down)), 0), rows - 1), y1 = min(y0 + 1, rows - 1)
            let wy = smooth(fy - Float(y0))
            for tx in 0..<size {
                let fx = (Float(tx) + 0.5) / Float(size) * Float(cols) - 0.5
                let x0 = min(max(Int(fx.rounded(.down)), 0), cols - 1), x1 = min(x0 + 1, cols - 1)
                let wx = smooth(fx - Float(x0))
                let top = grid[y0 * cols + x0] + (grid[y0 * cols + x1] - grid[y0 * cols + x0]) * wx
                let bottom = grid[y1 * cols + x0] + (grid[y1 * cols + x1] - grid[y1 * cols + x0]) * wx
                out[ty * size + tx] = top + (bottom - top) * wy
            }
        }
        return out
    }

    private static func image(_ colors: [SIMD3<Float>], width: Int, height: Int) -> CGImage? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(colors.count * 4)
        for c in colors {
            bytes += [UInt8(min(max(c.x, 0), 1) * 255), UInt8(min(max(c.y, 0), 1) * 255), UInt8(min(max(c.z, 0), 1) * 255), 255]
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func hsl(_ c: SIMD3<Float>) -> (Float, Float, Float) {
        let maxV = max(c.x, c.y, c.z), minV = min(c.x, c.y, c.z)
        let l = (maxV + minV) / 2
        guard maxV != minV else { return (0, 0, l) }
        let d = maxV - minV
        let s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
        var h: Float
        if maxV == c.x { h = (c.y - c.z) / d + (c.y < c.z ? 6 : 0) }
        else if maxV == c.y { h = (c.z - c.x) / d + 2 }
        else { h = (c.x - c.y) / d + 4 }
        return (h / 6, s, l)
    }

    private static func fromHSL(_ h: Float, _ s: Float, _ l: Float) -> SIMD3<Float> {
        guard s > 0 else { return SIMD3(l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue(_ t0: Float) -> Float {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return SIMD3(hue(h + 1 / 3), hue(h), hue(h - 1 / 3))
    }
}

/// Streams live 6×6 → 32×32 `ArtworkMesh` frames extracted from animated artwork video.
@Observable
@MainActor
final class LiveMeshSource {
    private(set) var mesh: ArtworkMesh?
    @ObservationIgnored private var seed: String = ""
    @ObservationIgnored private var sequence: Int = 0

    func reset(seed: String) {
        self.seed = seed
        sequence = 0
        mesh = nil
    }

    func show(frame pixelBuffer: CVPixelBuffer) {
        guard let sampled = ArtworkMesh.sampleGrid(from: pixelBuffer) else { return }
        let currentSeed = seed
        sequence += 1
        let frameId = "\(currentSeed)#\(sequence)"
        Task {
            let built = await Task.detached(priority: .utility) {
                ArtworkMesh(grid: sampled.grid, cols: sampled.cols, rows: sampled.rows, id: frameId, seed: currentSeed)
            }.value
            guard let built, self.seed == currentSeed else { return }
            self.mesh = built
        }
    }
}

extension EnvironmentValues {
    /// Where Now Playing's animated artwork video sends live mesh frames.
    @Entry var liveMeshSource: LiveMeshSource?
}

/// The mesh hung from `seam` (points from the top: where the artwork stops), its seam row held
/// above it so the backdrop runs on behind the artwork. A new mesh is drawn over the one on screen
/// and eased in over 0.9 s; the old one stays fully drawn underneath, so there's never a dark beat.
struct PlayerMeshBackdrop: View {
    let url: URL?
    let localFile: URL?
    var seam: CGFloat
    var liveMesh: ArtworkMesh? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceBlur
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layers: [Layer] = []

    struct Layer: Identifiable {
        let mesh: ArtworkMesh
        var opacity: Double
        var id: String { mesh.id }
    }

    var body: some View {
        ZStack {
            Color(white: 0.07)
            ForEach(layers) { layer in
                Canvas { context, size in
                    let seamY = min(max(seam, 0), size.height).rounded()
                    if seamY > 0.5 {
                        context.draw(Image(decorative: layer.mesh.seamRow, scale: 1).interpolation(.medium).resizable(),
                                     in: CGRect(x: 0, y: 0, width: size.width, height: seamY))
                    }
                    context.draw(Image(decorative: layer.mesh.texture, scale: 1).interpolation(.medium).resizable(),
                                 in: CGRect(x: 0, y: seamY, width: size.width, height: size.height - seamY))
                }
                .opacity(layer.opacity)
            }
        }
        .blur(radius: reduceBlur ? 0 : 32, opaque: true)
        // Enough scrim to keep white text off a bright sleeve, and no more.
        .overlay(LinearGradient(colors: [.black.opacity(0.06), .black.opacity(0.30)], startPoint: .top, endPoint: .bottom))
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: seam)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: localFile ?? url) { await load() }
        .onChange(of: liveMesh) { _, newMesh in
            guard let newMesh else { return }
            applyLive(newMesh)
        }
    }

    private func applyLive(_ mesh: ArtworkMesh) {
        guard layers.last?.mesh != mesh else { return }
        if layers.isEmpty || reduceMotion {
            layers = [Layer(mesh: mesh, opacity: 1)]
            return
        }
        layers = Array(layers.suffix(1)) + [Layer(mesh: mesh, opacity: 0)]
        withAnimation(.easeInOut(duration: 0.45)) {
            layers[layers.count - 1].opacity = 1
        }
    }

    private func load() async {
        guard let source = localFile ?? url else { return }
        if liveMesh != nil && !layers.isEmpty { return }
        let data: Data?
        if source.isFileURL {
            data = try? Data(contentsOf: source)
        } else {
            data = try? await URLSession.shared.data(from: source).0
        }
        guard let data, let image = UIImage(data: data), !Task.isCancelled else { return }
        if liveMesh != nil && !layers.isEmpty { return }
        let id = url?.absoluteString ?? source.absoluteString
        guard let mesh = await Task.detached(priority: .userInitiated, operation: { ArtworkMesh(image: image, id: id) }).value,
              !Task.isCancelled, layers.last?.mesh != mesh else { return }
        if layers.isEmpty || reduceMotion {
            layers = [Layer(mesh: mesh, opacity: 1)]
            return
        }
        // Whatever is mid-fade stays where it is; the new mesh fades in over the lot.
        layers = Array(layers.suffix(3)) + [Layer(mesh: mesh, opacity: 0)]
        withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.9)) { layers[layers.count - 1].opacity = 1 }
        try? await Task.sleep(for: .seconds(0.95))
        if !Task.isCancelled, let top = layers.last, top.mesh == mesh { layers = [Layer(mesh: mesh, opacity: 1)] }
    }
}
