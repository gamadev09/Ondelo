import SwiftUI

// Shared with the Mac app (`macOS/`): keep screen and navigation types out of this folder.

// The Android app's look (`ui/theme/Theme.kt`): Inter throughout, a black
// page, Apple-style greys, and translucent "glass" chrome with a hairline rim.

extension Font {
    /// Inter at [size] points, in one of the four weights the app ships.
    static func inter(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .medium: name = "Inter-Medium"
        case .semibold: name = "Inter-SemiBold"
        case .bold, .heavy, .black: name = "Inter-Bold"
        default: name = "Inter-Regular"
        }
        return .custom(name, size: size, relativeTo: .body)
    }
}

/// Android's Material type scale (`BitChordTypography`), by role.
enum TypeRole {
    case displayLarge, displayMedium, headlineLarge, headlineMedium, headlineSmall
    case titleLarge, titleMedium, titleSmall, bodyLarge, bodyMedium, bodySmall
    case labelLarge, labelMedium, labelSmall

    var font: Font {
        switch self {
        case .displayLarge: return .inter(34, .bold)
        case .displayMedium: return .inter(28, .bold)
        case .headlineLarge: return .inter(30, .bold)
        case .headlineMedium: return .inter(22, .bold)
        case .headlineSmall: return .inter(18, .bold)
        case .titleLarge: return .inter(20, .bold)
        case .titleMedium: return .inter(16, .semibold)
        case .titleSmall: return .inter(14, .semibold)
        case .bodyLarge: return .inter(15)
        case .bodyMedium: return .inter(14)
        case .bodySmall: return .inter(12, .medium)
        case .labelLarge: return .inter(13, .semibold)
        case .labelMedium: return .inter(12, .semibold)
        case .labelSmall: return .inter(11, .semibold)
        }
    }

    var tracking: CGFloat {
        switch self {
        case .displayLarge: return -0.5
        case .displayMedium, .headlineLarge: return -0.4
        case .headlineMedium: return -0.25
        case .headlineSmall, .titleLarge: return -0.2
        case .titleMedium: return -0.1
        case .titleSmall: return 0
        case .bodyLarge, .bodyMedium: return 0.1
        case .bodySmall, .labelSmall: return 0.2
        case .labelLarge, .labelMedium: return 0.15
        }
    }
}

extension View {
    func type(_ role: TypeRole) -> some View {
        font(role.font).tracking(role.tracking)
    }
}

extension Color {
    /// Android's `onSurfaceVariant`: secondary text.
    static let sonoraSecondary = Color(light: 0x6E6E73, dark: 0x8E8E93)
    /// Android's `surfaceVariant`: placeholders and filled controls.
    static let sonoraSurfaceVariant = Color(light: 0xF2F2F7, dark: 0x1C1C1E)
    /// Android's `background`.
    static let sonoraBackground = Color(light: 0xFFFFFF, dark: 0x000000)

    init(light: UInt32, dark: UInt32) {
        func colour(_ value: UInt32) -> UIColor {
            UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                    blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? colour(dark) : colour(light)
        })
        #else
        self.init(uiColor: UIColor { colour($0.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }

    /// In sRGB on the Mac, where reading components in any other colour space stops the app.
    var platformColor: UIColor {
        #if os(macOS)
        NSColor(self).usingColorSpace(.sRGB) ?? .black
        #else
        UIColor(self)
        #endif
    }

    var hsb: (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        platformColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }

    /// Linear blend toward [other] by [t] (Compose's `lerp`); iOS 17 has no `mix`.
    func blended(with other: Color, _ t: Double) -> Color {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        platformColor.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.platformColor.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(t)
        return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, opacity: a1 + (a2 - a1) * t)
    }

    init(hex: UInt32, opacity: Double = 1) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// The page gutter every screen's content sits at (`PAGE_GUTTER`).
let pageGutter: CGFloat = 16

extension View {
    /// True iOS 26 Liquid Glass when available, with frosted ultraThinMaterial fallback on iOS 17–25.
    @ViewBuilder
    func glass<S: InsettableShape>(_ shape: S, tint: Color = .clear, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self
                .glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(tint)
                    }
                }
                .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
                .clipShape(shape)
        }
    }

    /// Shows a menu's own label. The Mac otherwise draws a grey pop-up button with an arrow in its place.
    func customLabelMenu() -> some View {
        #if os(macOS)
        // The app's own switch can't be drawn in a menu: each one came out as two broken rows.
        menuStyle(.button).buttonStyle(.plain).toggleStyle(.automatic).menuIndicator(.hidden).fixedSize()
        #else
        self
        #endif
    }

    /// Lets a sideways shelf carry on under the Mac's lyrics and queue panel, and still scroll clear of it.
    func runsUnderPanel() -> some View {
        #if os(macOS)
        modifier(RunsUnderPanel())
        #else
        self
        #endif
    }

    /// Keeps a plain text field clear while it's being typed in. In a list, the Mac's text editor
    /// otherwise paints a black box over the field.
    func clearTextEditor(focused: Bool) -> some View {
        #if os(macOS)
        onChange(of: focused, initial: true) { _, focused in
            guard focused else { return }
            DispatchQueue.main.async {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                editor.drawsBackground = false
                (editor.superview as? NSClipView)?.drawsBackground = false
            }
        }
        #else
        self
        #endif
    }

    /// A soft highlight under the pointer, for rows that can be clicked (Mac only).
    func rowHover() -> some View {
        #if os(macOS)
        modifier(RowHover())
        #else
        self
        #endif
    }

    /// Names an icon-only button: the words VoiceOver reads, and the Mac's hover tooltip.
    func named(_ name: LocalizedStringKey) -> some View {
        help(name).accessibilityLabel(name)
    }

    /// The round button the Android toolbars use: a glass disc around a glyph.
    func glassDisc(size: CGFloat = 52) -> some View {
        frame(width: size, height: size).glass(Circle())
    }
}

/// Android's `PillSegmentedControl`: a glass capsule with a lighter pill
/// behind the selected segment.
struct PillSegmentedControl<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value
    var stretch = true
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { selection = value }
                } label: {
                    Text(label)
                        .type(.titleMedium)
                        .foregroundStyle(selection == value ? Color.primary : Color.primary.opacity(0.62))
                        .lineLimit(1)
                        .padding(.horizontal, stretch ? 8 : 22)
                        .frame(maxWidth: stretch ? .infinity : nil)
                        .frame(height: 40)
                        .background {
                            if selection == value {
                                Capsule().fill(Color.primary.opacity(0.16))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glass(Capsule())
    }
}

extension Color {
    /// Sonora's accent (`AccentRed` in the Android theme).
    /// On the Mac it's the logo's white (black in the light theme).
    #if os(macOS)
    static let sonoraAccent = Color.primary
    /// Text on a button filled with the accent.
    static let onSonoraAccent = Color(nsColor: .windowBackgroundColor)
    #else
    static let sonoraAccent = Color(red: 0xFA / 255, green: 0x2D / 255, blue: 0x48 / 255)
    static let onSonoraAccent = Color.white
    #endif
}

#if os(macOS)
extension EnvironmentValues {
    /// How much of the page's right side the lyrics or queue panel covers.
    @Entry var panelInset: CGFloat = 0
}

private struct RunsUnderPanel: ViewModifier {
    @Environment(\.panelInset) private var inset

    func body(content: Content) -> some View {
        content.contentMargins(.trailing, inset, for: .scrollContent).padding(.trailing, -inset)
    }
}

private struct RowHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hovering ? 0.07 : 0)).padding(-4))
            .onHover { hovering = $0 }
    }
}
#endif
