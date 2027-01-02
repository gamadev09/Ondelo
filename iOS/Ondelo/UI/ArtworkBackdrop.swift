// The Mac's wide pages keep their own background.
#if os(iOS)
import AVFoundation
import CoreImage
import SwiftUI

/// The colours behind an artist, album or playlist page, where they are in the artwork. They come from the picture, and
/// from its video while one is playing.
@Observable
@MainActor
final class ArtworkGlow {
    /// The whole background, small and already blurred: as wide as the page and four times as tall.
    private(set) var image: CGImage?
    @ObservationIgnored private var still: URL?
    @ObservationIgnored private var hasVideo = false

    private nonisolated static let side = 10
    private nonisolated static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func show(still url: URL?) async {
        guard let url, url != still, !hasVideo else { return }
        still = url
        guard let data = url.isFileURL ? try? Data(contentsOf: url) : try? await URLSession.shared.data(from: url).0 else {
            still = nil
            return
        }
        let small = await Task.detached(priority: .userInitiated) { CIImage(data: data).flatMap(Self.reduce) }.value
        // A slower, older picture must not replace a newer one, nor the video.
        guard let small, still == url, !hasVideo else { return }
        image = small
    }

    func show(frame: CVPixelBuffer) {
        let frame = CIImage(cvPixelBuffer: frame)
        Task {
            guard let small = await Task.detached(priority: .utility, operation: { Self.reduce(frame) }).value else { return }
            hasVideo = true
            image = small
        }
    }

    /// Averages the middle square down to a few pixels, tones each of them, and paints the background with them.
    private nonisolated static func reduce(_ input: CIImage) -> CGImage? {
        let full = input.extent, edge = min(full.width, full.height)
        guard edge > 0 else { return nil }
        let square = CGRect(x: full.midX - edge / 2, y: full.midY - edge / 2, width: edge, height: edge)
        let scale = CGFloat(side) / edge
        let small = input.cropped(to: square).transformed(by: CGAffineTransform(translationX: -square.minX, y: -square.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        context.render(small, toBitmap: &pixels, rowBytes: side * 4, bounds: CGRect(x: 0, y: 0, width: side, height: side),
                       format: .RGBA8, colorSpace: nil)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            var rgb = (0..<3).map { Double(pixels[i + $0]) / 255 }
            let grey = 0.3 * rgb[0] + 0.59 * rgb[1] + 0.11 * rgb[2]
            // Averaging and blurring wash colour out, so some is put back.
            rgb = rgb.map { min(max(grey + ($0 - grey) * 1.35, 0), 1) }
            let dim = min(1, 0.42 / max(grey, 0.01))
            for c in 0..<3 { pixels[i + c] = UInt8(rgb[c] * dim * 255) }
            pixels[i + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return paint(cg)
    }

    /// The artwork and its mirror images above and below, so its colours carry on past its edges, blurred together.
    private nonisolated static func paint(_ tile: CGImage) -> CGImage? {
        let width = 48
        guard let canvas = CGContext(data: nil, width: width, height: width * 4, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        // From the foot up: upright, mirrored, upright (the picture's own place is the third), mirrored.
        for row in 0..<4 {
            canvas.saveGState()
            canvas.translateBy(x: 0, y: CGFloat(row * width))
            if row % 2 == 1 {
                canvas.translateBy(x: 0, y: CGFloat(width))
                canvas.scaleBy(x: 1, y: -1)
            }
            canvas.draw(tile, in: CGRect(x: 0, y: 0, width: width, height: width))
            canvas.restoreGState()
        }
        guard let sharp = canvas.makeImage() else { return nil }
        let image = CIImage(cgImage: sharp)
        let soft = image.clampedToExtent().applyingGaussianBlur(sigma: Double(width) * 0.11).cropped(to: image.extent)
        return context.createCGImage(soft, from: image.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    }
}

extension EnvironmentValues {
    /// Where a page's video sends its colours.
    @Entry var artworkGlow: ArtworkGlow?
}

/// The page's background: the artwork's own colours, continuing past its edges. Around the picture it matches what's beside
/// it, mirrored above and below, so the picture has no edge to see.
struct ArtworkBackdrop: View {
    var glow: ArtworkGlow

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            ZStack(alignment: .top) {
                Color(white: 0.09)
                GlowLayer(image: glow.image)
                    .frame(width: side, height: side * 4)
                    .offset(y: ArtworkFade.top - side)
                LinearGradient(stops: [.init(color: .black.opacity(0.12), location: 0),
                                       .init(color: .black.opacity(0.18), location: 0.4),
                                       .init(color: .black.opacity(0.5), location: 0.75),
                                       .init(color: .black.opacity(0.62), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: side, height: geo.size.height, alignment: .top)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shows the background and blends each change of colour into the next.
private struct GlowLayer: UIViewRepresentable {
    var image: CGImage?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.contentsGravity = .resize
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let layer = view.layer
        guard let image, layer.contents.map({ $0 as AnyObject !== image }) ?? true else { return }
        if let old = layer.presentation()?.contents ?? layer.contents {
            let blend = CABasicAnimation(keyPath: "contents")
            blend.fromValue = old
            blend.toValue = image
            blend.duration = LoopingHLSPlayerView.sampleEvery
            layer.add(blend, forKey: "contents")
        } else {
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = 1
            appear.duration = 0.5
            layer.add(appear, forKey: "appear")
        }
        layer.contents = image
    }
}

/// How a page's picture melts into its background.
struct ArtworkFade: ViewModifier {
    /// Starts flush at the top edge so album art and artist portraits aren't cut off.
    static let top: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // Under the name, and fading away with the picture.
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.42)], startPoint: .center, endPoint: .bottom).allowsHitTesting(false) }
            .mask { LinearGradient(stops: Self.stops, startPoint: .top, endPoint: .bottom) }
            .padding(.top, Self.top)
    }

    /// Fully opaque through the upper artwork, eased softly into the backdrop at the bottom.
    private static let stops: [Gradient.Stop] = {
        func eased(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        let steps = (0...10).map { Double($0) / 10 }
        return [.init(color: .black, location: 0.0), .init(color: .black, location: 0.68)]
            + steps.map { .init(color: .black.opacity(1 - eased($0)), location: 0.68 + $0 * 0.32) }
    }()
}
#endif
