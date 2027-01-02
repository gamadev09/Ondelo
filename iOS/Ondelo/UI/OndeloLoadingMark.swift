import SwiftUI

/// Ondelo's signature Orbital Split-Arcs loading indicator (icon only, no text),
/// matching Kotlin's `OndeloLoadingMark`: outer split arcs rotate clockwise while
/// inner arcs counter-rotate and gently breathe.
struct OndeloLoadingMark: View {
    var size: CGFloat = 44
    var color: Color = .primary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let outerProgress = Self.fastOutSlowIn(t.truncatingRemainder(dividingBy: 2.1) / 2.1)
            let outerAngle = outerProgress * 360

            let innerProgress = Self.fastOutSlowIn(t.truncatingRemainder(dividingBy: 1.5) / 1.5)
            let innerAngle = (1 - innerProgress) * 360

            let alphaCycle = t.truncatingRemainder(dividingBy: 1.5) / 0.75
            let alphaLinear = alphaCycle <= 1 ? alphaCycle : 2 - alphaCycle
            let innerAlpha = 0.48 + (1.0 - 0.48) * Self.fastOutSlowIn(alphaLinear)

            Canvas { canvas, canvasSize in
                let minDim = min(canvasSize.width, canvasSize.height)
                let strokeWidth = minDim * 0.115
                let style = StrokeStyle(lineWidth: strokeWidth, lineCap: .butt)
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let outerRadius = (minDim - strokeWidth) / 2
                let innerRadius = (minDim - strokeWidth) * 0.55 / 2

                func strokeArc(radius: CGFloat, start: Double, color: Color) {
                    var path = Path()
                    path.addArc(center: center, radius: radius,
                                startAngle: .degrees(start),
                                endAngle: .degrees(start + 90),
                                clockwise: false)
                    canvas.stroke(path, with: .color(color), style: style)
                }

                // Outer split arcs (top-left & bottom-right quadrants of Ondelo mark)
                strokeArc(radius: outerRadius, start: 180 + outerAngle, color: color)
                strokeArc(radius: outerRadius, start: 0 + outerAngle, color: color)

                // Inner split arcs (top-right & bottom-left quadrants, ~55% radius)
                let innerColor = color.opacity(innerAlpha)
                strokeArc(radius: innerRadius, start: 270 + innerAngle, color: innerColor)
                strokeArc(radius: innerRadius, start: 90 + innerAngle, color: innerColor)
            }
            .frame(width: size, height: size)
        }
        .accessibilityLabel("Loading")
    }

    /// Evaluates Material/Compose `FastOutSlowInEasing` (`cubic-bezier(0.4, 0.0, 0.2, 1.0)`).
    private static func fastOutSlowIn(_ x: Double) -> Double {
        let clamped = min(max(x, 0), 1)
        if clamped == 0 || clamped == 1 { return clamped }
        // Newton-Raphson solve for curve parameter u where Bx(u) == clamped.
        let p1x = 0.4, p2x = 0.2
        var u = clamped
        for _ in 0..<6 {
            let inv = 1 - u
            let bx = 3 * inv * inv * u * p1x + 3 * inv * u * u * p2x + u * u * u
            let dbx = 3 * inv * inv * p1x + 6 * inv * u * (p2x - p1x) + 3 * u * u * (1 - p2x)
            if abs(dbx) < 1e-6 { break }
            u = min(max(u - (bx - clamped) / dbx, 0), 1)
        }
        let inv = 1 - u
        return 3 * inv * u * u + u * u * u
    }
}

/// Centered full-width Orbital Split-Arcs loading state (matching Kotlin's `OndeloLoadingState`).
struct OndeloLoadingState: View {
    var size: CGFloat = 44
    var color: Color = .primary

    var body: some View {
        OndeloLoadingMark(size: size, color: color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 72)
    }
}
