import CoreImage
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import WidgetKit

/// Colours taken from the playing artwork: an accent for Now Playing and
/// the widget, and a few shades for the animated background.
struct ArtworkPalette: Equatable {
    var accent: Color
    var shades: [Color]
    var hex: String
    /// Muted, darkened thirds of the artwork, top to bottom: the player's backdrop.
    var backdrop: [Color] = [Color(hex: 0x3A3F5C), Color(hex: 0x4A3A4A), Color(hex: 0x2E2228)]
    /// How bright the brightest part of the player's background is (WCAG luminance, after its
    /// light scrim): what a highlight has to stand out from. Dark for the fallback.
    var backdropLuminance: Double = 0.05

    #if os(macOS)
    /// The logo's silver and navy.
    static let fallback = ArtworkPalette(accent: .white, shades: [Color(hex: 0xC3CDE2), Color(hex: 0x3D5573), Color(hex: 0x16202E)], hex: "C3CDE2")
    #else
    static let fallback = ArtworkPalette(accent: .white, shades: [.sonoraAccent, .purple, .blue], hex: "FA2D48")
    #endif

    /// The average colour of each third of the image, then lifted so it reads on black.
    static func from(_ image: UIImage) -> ArtworkPalette? {
        guard let cg = image.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let extent = input.extent
        var colours: [UIColor] = []
        for third in 0..<3 {
            let rect = CGRect(x: extent.minX, y: extent.minY + extent.height * CGFloat(third) / 3,
                              width: extent.width, height: extent.height / 3)
            guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input,
                                                                             kCIInputExtentKey: CIVector(cgRect: rect)]),
                  let output = filter.outputImage else { continue }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            colours.append(UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                                   blue: CGFloat(pixel[2]) / 255, alpha: 1))
        }
        guard !colours.isEmpty else { return nil }
        let lifted = colours.map(lift)
        let backdrop = colours.map(mute).map(Color.init)
        let best = lifted.max { saturation($0) < saturation($1) } ?? lifted[0]
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        best.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hex = String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
        // The mesh behind the player is the cover's own colours under a light scrim (18% on
        // average), so its brightest third is the brightest the background gets.
        let brightest = (colours.map { Color($0).relativeLuminance }.max() ?? 0) * 0.82
        return ArtworkPalette(accent: Color(accentTone(best)).readable(on: brightest), shades: lifted.map(Color.init), hex: hex,
                              backdrop: backdrop.count == 3 ? backdrop : ArtworkPalette.fallback.backdrop,
                              backdropLuminance: brightest)
    }

    private static func saturation(_ colour: UIColor) -> CGFloat {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        colour.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return s * v
    }

    /// The player's backdrop tone: the colour kept, toned down so white text reads on it.
    private static func mute(_ colour: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        colour.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return UIColor(hue: h, saturation: min(s * 0.9, 0.5), brightness: min(max(v * 0.62, 0.2), 0.46), alpha: 1)
    }

    /// The accent for active controls and chords: a light, warm-leaning pastel of the artwork.
    private static func accentTone(_ colour: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        colour.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return UIColor(hue: h, saturation: min(max(s, 0.4), 0.62), brightness: 0.98, alpha: 1)
    }

    private static func lift(_ colour: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        colour.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return UIColor(hue: h, saturation: min(max(s, 0.35) * 1.15, 0.9), brightness: max(v, 0.72), alpha: 1)
    }
}

extension Color {
    /// WCAG relative luminance.
    var relativeLuminance: Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        platformColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ c: CGFloat) -> Double { let c = Double(c); return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// This colour, made to stand out (3:1) from a background of luminance [background], keeping
    /// its hue: lightened first, as suits the usual dark background; where the background is too
    /// bright for that, deeper and richer instead, so it still reads as colour rather than white.
    /// The same rule as the Android player's `readableOn`.
    func readable(on background: Double, minContrast: Double = 3) -> Color {
        func clears(_ c: Color) -> Bool {
            let l = c.relativeLuminance
            return (max(l, background) + 0.05) / (min(l, background) + 0.05) >= minContrast
        }
        if clears(self) { return self }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        platformColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let maxV = max(r, g, b), minV = min(r, g, b)
        let l0 = (maxV + minV) / 2
        let d = maxV - minV
        let s0 = d == 0 ? 0 : (l0 > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV))
        var h: CGFloat = 0
        if d != 0 {
            if maxV == r { h = (g - b) / d + (g < b ? 6 : 0) } else if maxV == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6
        }
        func hsl(_ s: CGFloat, _ l: CGFloat) -> Color {
            let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
            func ch(_ t0: CGFloat) -> CGFloat {
                var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
                if t < 1 / 6 { return p + (q - p) * 6 * t }
                if t < 1 / 2 { return q }
                if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
                return p
            }
            return Color(red: Double(ch(h + 1 / 3)), green: Double(ch(h)), blue: Double(ch(h - 1 / 3)), opacity: Double(a))
        }
        var l = l0
        while l < 0.92 { l = min(l + 0.02, 0.92); let c = hsl(s0, l); if clears(c) { return c } }
        let deepS = max(s0, 0.6)
        l = l0
        while l > 0.22 { l = max(l - 0.02, 0.22); let c = hsl(deepS, l); if clears(c) { return c } }
        return hsl(deepS, 0.22)
    }
}

/// Keeps the widgets in step with the player.
@MainActor
enum WidgetBridge {
    private static var last: NowPlayingSnapshot?

    static func update(song: Song?, isPlaying: Bool, elapsed: Double, duration: Double,
                       tint: String?, upNext: [QueueItemSnapshot] = []) {
        guard SharedStore.container != nil else { return }
        guard let song else {
            if last != nil {
                SharedStore.write(nil)
                last = nil
                WidgetCenter.shared.reloadAllTimelines()
            }
            return
        }
        let snapshot = NowPlayingSnapshot(videoId: song.videoId, title: song.title, artist: song.artist,
                                          isPlaying: isPlaying, elapsed: elapsed, duration: duration,
                                          updated: Date(), tint: tint, upNext: upNext)
        // Only what a widget shows; elapsed time changes don't warrant a reload.
        if let last, last.videoId == snapshot.videoId, last.isPlaying == snapshot.isPlaying,
           last.tint == snapshot.tint, last.upNext == snapshot.upNext {
            return
        }
        last = snapshot
        SharedStore.write(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func saveArtwork(_ image: UIImage) {
        guard let url = SharedStore.artworkURL,
              let data = image.preparingThumbnail(of: CGSize(width: 300, height: 300))?.jpegData(compressionQuality: 0.85)
        else { return }
        try? data.write(to: url, options: .atomic)
    }
}
