import AppKit
import SwiftUI

// The shared iOS code names some UIKit types and iOS-only SwiftUI modifiers.
// These are their Mac equivalents, with just the members that code uses, so
// the shared files stay free of `#if`s.

typealias UIColor = NSColor
typealias UIImage = NSImage
typealias UIFont = NSFont

extension NSFont {
    var lineHeight: CGFloat { ascender - descender }
}

extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }

    /// Aspect-fits the image into [size], in pixels.
    func preparingThumbnail(of size: CGSize) -> NSImage? {
        guard let source = cgImage else { return nil }
        let scale = min(size.width / CGFloat(source.width), size.height / CGFloat(source.height))
        let width = max(Int(CGFloat(source.width) * scale), 1)
        let height = max(Int(CGFloat(source.height) * scale), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { NSImage(cgImage: $0) }
    }

    func jpegData(compressionQuality: CGFloat) -> Data? {
        cgImage.flatMap {
            NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
        }
    }
}

// MARK: Views

/// A layer-backed view with UIKit's top-left origin and layout callback.
class UIView: NSView {
    class var layerClass: AnyClass { CALayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func makeBackingLayer() -> CALayer { (Self.layerClass as! CALayer.Type).init() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { get { false } set {} }

    var backgroundColor: NSColor? {
        get { layer?.backgroundColor.flatMap(NSColor.init(cgColor:)) }
        set { layer?.backgroundColor = newValue?.cgColor }
    }

    var isUserInteractionEnabled = true
    override func hitTest(_ point: NSPoint) -> NSView? { isUserInteractionEnabled ? super.hitTest(point) : nil }

    func setNeedsLayout() { needsLayout = true }
    func layoutSubviews() {}
    override func layout() {
        super.layout()
        layoutSubviews()
    }
}

/// Lets a `UIViewRepresentable` in the shared code host an `NSView`.
protocol UIViewRepresentable: NSViewRepresentable where NSViewType == UIViewType {
    associatedtype UIViewType: NSView
    @MainActor func makeUIView(context: Context) -> UIViewType
    @MainActor func updateUIView(_ uiView: UIViewType, context: Context)
    @MainActor static func dismantleUIView(_ uiView: UIViewType, coordinator: Coordinator)
    @MainActor func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize?
}

@MainActor
extension UIViewRepresentable {
    func makeNSView(context: Context) -> UIViewType { makeUIView(context: context) }
    func updateNSView(_ nsView: UIViewType, context: Context) { updateUIView(nsView, context: context) }
    static func dismantleNSView(_ nsView: UIViewType, coordinator: Coordinator) { dismantleUIView(nsView, coordinator: coordinator) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UIViewType, context: Context) -> CGSize? {
        sizeThatFits(proposal, uiView: nsView, context: context)
    }
    static func dismantleUIView(_ uiView: UIViewType, coordinator: Coordinator) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize? { nil }
}

func UIGraphicsPushContext(_ context: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
}

func UIGraphicsPopContext() { NSGraphicsContext.restoreGraphicsState() }

// MARK: Screen and app

@MainActor
enum UIScreen {
    enum main {
        static var scale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }
        static var bounds: CGRect { NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800) }
    }
}

@MainActor
final class UIApplication {
    static let shared = UIApplication()
    private var activity: NSObjectProtocol?

    /// Keeps the display awake while lyrics are up.
    var isIdleTimerDisabled = false {
        didSet {
            guard isIdleTimerDisabled != oldValue else { return }
            if isIdleTimerDisabled {
                activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Showing lyrics")
            } else if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
        }
    }
}

@MainActor
enum UIPasteboard {
    enum general {
        static var string: String? {
            get { NSPasteboard.general.string(forType: .string) }
            set {
                NSPasteboard.general.clearContents()
                if let newValue { NSPasteboard.general.setString(newValue, forType: .string) }
            }
        }
    }
}

// MARK: Modifiers with no Mac meaning

enum CompatTitleMode { case inline, large, automatic }
enum CompatBar { case navigationBar, tabBar }
enum CompatCapitalization { case never, words, sentences, characters }
enum CompatKeyboard { case URL, `default` }
enum CompatTextContent { case givenName }

extension View {
    func navigationBarTitleDisplayMode(_ mode: CompatTitleMode) -> some View { self }
    func toolbar(_ visibility: Visibility, for bar: CompatBar) -> some View { self }
    func toolbarBackground(_ visibility: Visibility, for bar: CompatBar) -> some View { self }
    func textInputAutocapitalization(_ style: CompatCapitalization) -> some View { self }
    func keyboardType(_ type: CompatKeyboard) -> some View { self }
    func textContentType(_ type: CompatTextContent) -> some View { self }
}

extension ToolbarItemPlacement {
    static var topBarTrailing: ToolbarItemPlacement { .primaryAction }
}

/// Mac lists reorder by dragging at any time, so there's no edit mode to enter.
struct EditButton: View {
    var body: some View { EmptyView() }
}

/// The phone's floating bars; the Mac window insets its content itself.
enum FloatingBars {
    static func inset(hasMiniPlayer: Bool) -> CGFloat { 0 }
}
