import AppKit
import QuartzCore
import SwiftUI

/// Moves the lyrics from line to line. SwiftUI's animated `scrollTo` ignores the
/// curve and length it's given on the Mac and all but jumps, so this moves the
/// scroll view itself, a step on every tick of the lyric clock, along the
/// iPhone's curve.
@MainActor
final class LyricScroller: LyricClockListener {
    static let space = "lyrics"

    /// Each line's place in the scrolled content.
    var rows: [Int: CGRect] = [:]
    var onUserScroll: (() -> Void)?
    fileprivate weak var scrollView: NSScrollView?

    private struct Move {
        var from: CGFloat
        var row: Int
        var start: CFTimeInterval
        var length: Double
    }

    private var move: Move?
    private var pending: Int?
    private let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 0), endControlPoint: UnitPoint(x: 0, y: 1))

    /// Puts [row] a fifth of the way down, over [seconds] (0: at once).
    func scroll(to row: Int, over seconds: Double) {
        guard let scrollView, rows[row] != nil else {
            pending = row
            return
        }
        pending = nil
        move = Move(from: scrollView.contentView.bounds.origin.y, row: row, start: CACurrentMediaTime(), length: seconds)
        step()
    }

    func cancel() { move = nil }

    func lyricClockDidTick(_ positionMs: Int) {
        if let pending { scroll(to: pending, over: 0) } else { step() }
    }

    private func step() {
        guard let move, let scrollView, let row = rows[move.row] else { return }
        let clip = scrollView.contentView
        let furthest = max((scrollView.documentView?.frame.height ?? 0) - clip.bounds.height, 0)
        // Read afresh each step, so a line that grows on the way (a translation arriving) still lands right.
        let target = min(max(row.minY + (row.height - clip.bounds.height) * 0.2, 0), furthest)
        let t = move.length > 0 ? min((CACurrentMediaTime() - move.start) / move.length, 1) : 1
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: move.from + (target - move.from) * curve.value(at: t)))
        scrollView.reflectScrolledClipView(clip)
        if t >= 1 { self.move = nil }
    }
}

/// Finds the scroll view around the lyrics, and notices the wheel or trackpad being used on it.
struct LyricScrollProbe: NSViewRepresentable {
    let scroller: LyricScroller

    final class Probe: NSView {
        var scroller: LyricScroller?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            scroller?.scrollView = enclosingScrollView
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    if let view = self?.enclosingScrollView, event.window === view.window, event.scrollingDeltaY != 0,
                       view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                        self?.scroller?.cancel()
                        self?.scroller?.onUserScroll?()
                    }
                }
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.scroller = scroller
        return probe
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}
