import Foundation

// MARK: - Clock (Android: ui/player/LyricClock.kt)

/// Reconciles the frame-driven lyric clock with the player's position reports.
///
/// Comparing a fresh report with the already-advanced display clock mistakes
/// delivery delay for a seek and rewinds the words. Instead it is compared with
/// where the previous *report* should have reached in the elapsed wall-clock
/// time: ordinary jitter stays monotonic, while a real seek is a large
/// discontinuity and resets at once. Create one per track.
///
/// Time passing only moves the lyrics while ``isAdvancing``: a player says it is
/// playing a little before its clock moves, and carried forward over that wait
/// the lyrics would run ahead of the song, then freeze until it caught up.
struct LyricClockReconciler: Sendable {
    /// Safely above one delayed report, but below a meaningful lyric seek.
    static let seekDiscontinuityMs = 1_250

    private var lastReportedMs: Int
    private var lastObservedAtMs: Int
    private var wasPlaying: Bool
    /// The reports have moved since the last jump.
    private var hasMoved: Bool

    var isAdvancing: Bool { wasPlaying && hasMoved }

    init(initialReportedMs: Int, initialObservedAtMs: Int, initialPlaying: Bool) {
        lastReportedMs = initialReportedMs
        lastObservedAtMs = initialObservedAtMs
        wasPlaying = initialPlaying
        hasMoved = initialPlaying
    }

    /// The position the lyrics should show, given what they showed and a new
    /// report observed at `observedAtMs` (a monotonic clock, in ms).
    mutating func reconcile(displayedMs: Int, reportedMs: Int, observedAtMs: Int, isPlaying: Bool) -> Int {
        let elapsedMs = max(observedAtMs - lastObservedAtMs, 0)
        let expectedMs = lastReportedMs + (isAdvancing ? elapsedMs : 0)
        let jumped = abs(reportedMs - expectedMs) > Self.seekDiscontinuityMs
        // Once playback stops there is nothing to smooth: settle on the real
        // position so pausing cannot leave a word ahead.
        let discontinuity = !isPlaying || jumped

        if jumped {
            hasMoved = false
        } else if isPlaying, reportedMs != lastReportedMs {
            hasMoved = true
        }
        lastReportedMs = reportedMs
        lastObservedAtMs = observedAtMs
        wasPlaying = isPlaying

        return discontinuity ? reportedMs : max(displayedMs, reportedMs)
    }
}

// MARK: - Focus (Android: ui/player/LyricFocus.kt, PlayerLyrics.scrollLead)

enum LyricFocus {
    /// The rows to keep lit at `positionMs`: the latest line whose stamp has
    /// passed, plus every earlier line still being sung (overlapping vocals).
    /// Only lines that state an end can overlap; plain LRC never invents one.
    static func activeRows(_ lines: [LyricLine], positionMs: Int) -> [Int] {
        guard let latest = currentIndex(lines, positionMs: positionMs) else { return [] }
        return (0...latest).filter { index in
            let line = lines[index]
            guard index != latest else { return true }
            guard !line.isGap, let start = line.timeMs else { return false }
            let end = [line.endMs, line.background?.words.last?.endMs].compactMap { $0 }.max()
            guard let end else { return false }
            return start <= positionMs && positionMs < end
        }
    }

    /// The line the cursor is on: the last whose stamp has passed, or nil before the first.
    static func currentIndex(_ lines: [LyricLine], positionMs: Int) -> Int? {
        lines.lastIndex { ($0.timeMs ?? .max) <= positionMs }
    }

    /// How long before a line lands the panel starts moving to it, and how
    /// long the move takes: the silence between the end of the current line and
    /// the next one's stamp, kept within 350–500 ms.
    static func scrollLeadMs(_ lines: [LyricLine], positionMs: Int) -> Int {
        guard let current = currentIndex(lines, positionMs: positionMs), current + 1 < lines.count,
              let next = lines[current + 1].timeMs else {
            return scrollLeadRange.lowerBound
        }
        let end = lines[current].endMs ?? lines[current].timeMs ?? next
        return min(max(next - end, scrollLeadRange.lowerBound), scrollLeadRange.upperBound)
    }

    static let scrollLeadRange = 350...500
}

// MARK: - Offset (Android: ui/player/LyricsOffsetSheet.kt)

/// Shifting every synced lyric against the playback clock. Positive values
/// delay the lyrics (+500 ms lights each line later), negative bring them forward.
enum LyricsOffset {
    static let minMs = -5_000
    static let maxMs = 5_000
    static var range: ClosedRange<Int> { minMs...maxMs }
    /// What the − and + buttons move by.
    static let stepMs = 100

    static func clamp(_ offsetMs: Int) -> Int { min(max(offsetMs, minMs), maxMs) }

    /// The lyric clock for a playback position. Never negative.
    static func adjustedPosition(positionMs: Int, offsetMs: Int) -> Int { max(positionMs - offsetMs, 0) }

    /// Where to seek so that tapping a line lands on it with the offset applied.
    static func seekTarget(lineTimeMs: Int, offsetMs: Int) -> Int { max(lineTimeMs + offsetMs, 0) }

    static func decreased(_ offsetMs: Int) -> Int { clamp(offsetMs - stepMs) }
    static func increased(_ offsetMs: Int) -> Int { clamp(offsetMs + stepMs) }
    static func canDecrease(_ offsetMs: Int) -> Bool { offsetMs > minMs }
    static func canIncrease(_ offsetMs: Int) -> Bool { offsetMs < maxMs }

    /// "+0.5 s", "−1.2 s": the readout, with the sign always shown.
    static func formatted(_ offsetMs: Int) -> String {
        String(format: "%+.1f s", Double(offsetMs) / 1_000)
    }
}
