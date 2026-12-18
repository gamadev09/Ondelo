import AppKit

/// Sonora's five bars, the shape in the app icon. A template, so the menu bar colours it.
enum MenuBarIcon {
    static let image: NSImage = {
        // Left edge, bottom and height of each bar, in a 256 x 243 drawing.
        let bars: [(x: CGFloat, y: CGFloat, height: CGFloat)] = [(0, 51, 101), (55, 60, 163), (109, 0, 243), (164, 20, 162), (218, 90, 101)]
        let scale: CGFloat = 16 / 256
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for bar in bars {
                let width = 38 * scale
                NSBezierPath(roundedRect: NSRect(x: 1 + bar.x * scale, y: 1.4 + bar.y * scale, width: width, height: bar.height * scale),
                             xRadius: width / 2, yRadius: width / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Sonora"
        return image
    }()
}
