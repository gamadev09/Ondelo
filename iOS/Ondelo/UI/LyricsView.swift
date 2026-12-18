import SwiftUI
import QuartzCore

/// The lyrics pane of Now Playing (Android `LyricsPanel`): big bold lines
/// that follow the song, word by word when the source has it, dimming and
/// softening with distance from the one being sung.
struct LyricsView: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        content
    }

    @ViewBuilder private var content: some View {
        if let lyrics = player.lyrics {
            LyricLines(lyrics: lyrics)
        } else if player.lyricsLoading {
            LyricsSkeleton()
        } else {
            VStack(spacing: 12) {
                Image(systemName: "quote.bubble").font(.largeTitle)
                Text("No lyrics found").font(.inter(17, .semibold))
                Button("Try Again") { player.reloadLyrics() }.buttonStyle(.bordered).tint(.white)
            }
            .opacity(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Subtle centered loading state while lyrics sources resolve.
private struct LyricsSkeleton: View {
    var body: some View {
        ProgressView()
            .controlSize(.regular)
            .tint(.white.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Options

/// Behind the sliders button: sources, translation language, timing and size.
struct LyricsOptionsSheet: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    private var offset: Int { player.currentSong.flatMap { settings.lyricsOffsets[$0.videoId] } ?? 0 }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                if let lyrics = player.lyrics {
                    Section {
                        LabeledContent("Source", value: lyrics.source)
                        Button("Search Again") { player.reloadLyrics(); dismiss() }
                    }
                }
                Section {
                    NavigationLink("Lyrics Sources") { LyricsSourcesView() }
                    Toggle("Prefer word-by-word lyrics", isOn: $settings.preferWordSync)
                    Picker("Translate to", selection: Binding(get: { settings.translationLanguage }, set: {
                        settings.translationLanguage = $0
                        player.refreshLyricsOverlay()
                    })) {
                        ForEach(TranslationLanguages.all, id: \.code) { Text($0.name).tag($0.code) }
                    }
                }
                if player.lyrics?.isSynced == true {
                    Section("Timing") {
                        Stepper {
                            Text(offset == 0 ? "In sync" : LyricsOffset.formatted(offset))
                        } onIncrement: {
                            setOffset(LyricsOffset.increased(offset))
                        } onDecrement: {
                            setOffset(LyricsOffset.decreased(offset))
                        }
                        if offset != 0 { Button("Reset Timing", role: .destructive) { setOffset(0) } }
                    }
                }
                Section("Text size") {
                    Slider(value: $settings.lyricsTextSize, in: 22...44, step: 1)
                }
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func setOffset(_ ms: Int) {
        guard let id = player.currentSong?.videoId else { return }
        settings.lyricsOffsets[id] = ms == 0 ? nil : ms
    }
}

// MARK: - Lines

/// The lyric clock, advanced every frame (Android `LyricClock`): monotonic
/// between position reports, reset at once on a seek, and holding the
/// lit rows and where the panel should scroll (with Android's run-up).
/// A lyric line drawn straight off the clock, every frame, without SwiftUI.
@MainActor
protocol LyricClockListener: AnyObject {
    func lyricClockDidTick(_ positionMs: Int)
}

@MainActor
@Observable
final class LyricFrameClock {
    private(set) var ms = 0
    private(set) var current: Int?
    private(set) var active: Set<Int> = []
    private(set) var scrollTarget: Int?
    private(set) var leadMs = LyricFocus.scrollLeadRange.lowerBound

    @ObservationIgnored var lines: [LyricLine] = []
    @ObservationIgnored var offsetMs = 0
    @ObservationIgnored private var reconciler: LyricClockReconciler?
    @ObservationIgnored private var trackId: String?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private lazy var proxy = Proxy(self)
    @ObservationIgnored private let listeners = NSHashTable<AnyObject>.weakObjects()

    func addListener(_ listener: LyricClockListener) { listeners.add(listener) }
    func removeListener(_ listener: LyricClockListener) { listeners.remove(listener) }

    private final class Proxy: NSObject {
        weak var clock: LyricFrameClock?
        init(_ clock: LyricFrameClock) { self.clock = clock }
        @objc func tick() { MainActor.assumeIsolated { clock?.tick() } }
    }

    func start() {
        guard link == nil else { return }
        #if os(macOS)
        guard let link = NSScreen.main?.displayLink(target: proxy, selector: #selector(Proxy.tick)) else { return }
        #else
        let link = CADisplayLink(target: proxy, selector: #selector(Proxy.tick))
        #endif
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
        tick()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func tick() {
        let player = PlayerController.shared
        let now = Int(CACurrentMediaTime() * 1000)
        let reported = Int(player.livePosition * 1000)
        let id = player.currentSong?.videoId
        if id != trackId || reconciler == nil {
            trackId = id
            reconciler = LyricClockReconciler(initialReportedMs: reported, initialObservedAtMs: now,
                                              initialPlaying: player.isPlaying)
        }
        let raw = reconciler!.reconcile(displayedMs: ms + offsetMs, reportedMs: reported,
                                        observedAtMs: now, isPlaying: player.isPlaying)
        let position = LyricsOffset.adjustedPosition(positionMs: raw, offsetMs: offsetMs)
        if position != ms { ms = position }
        for case let listener as LyricClockListener in listeners.allObjects {
            listener.lyricClockDidTick(position)
        }
        let currentIndex = LyricFocus.currentIndex(lines, positionMs: position)
        if currentIndex != current { current = currentIndex }
        let lit = Set(LyricFocus.activeRows(lines, positionMs: position))
        if lit != active { active = lit }
        // Start moving to the next line a run-up before it lands.
        let lead = LyricFocus.scrollLeadMs(lines, positionMs: position)
        var target = currentIndex
        let nextIndex = (currentIndex ?? -1) + 1
        if nextIndex < lines.count, let next = lines[nextIndex].timeMs, next - position <= lead { target = nextIndex }
        if target != scrollTarget {
            leadMs = lead
            scrollTarget = target
        }
    }
}

private struct LyricLines: View {
    let lyrics: Lyrics
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    @State private var clock = LyricFrameClock()
    @State private var userScrollingUntil: Date = .distantPast
    #if os(macOS)
    @State private var scroller = LyricScroller()
    #endif

    private var offset: Int { player.currentSong.flatMap { settings.lyricsOffsets[$0.videoId] } ?? 0 }

    private var activeIndex: Int? { lyrics.isSynced ? clock.current : nil }

    var body: some View {
        let active = activeIndex
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    if let note = player.lyricsOverlayNote {
                        Text(note).font(.caption).opacity(0.6)
                    } else if player.lyricsOverlayLoading {
                        HStack(spacing: 6) { ProgressView().controlSize(.small).tint(.white); Text("Translatingâ€¦") }
                            .font(.caption).opacity(0.6)
                    }
                    ForEach(lyrics.lines) { line in
                        let index = line.id
                        LyricLineView(line: line, isActive: lyrics.isSynced && (index == active || clock.active.contains(index)),
                                      isPast: (active ?? -1) > index && !clock.active.contains(index), clock: clock,
                                      distance: active.map { abs(index - $0) } ?? 0,
                                      synced: lyrics.isSynced,
                                      romanization: player.lyricsRomanization[line.id],
                                      translation: player.lyricsTranslation[line.id],
                                      offset: offset)
                            .id(line.id)
                            #if os(macOS)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LyricScroller.space)) } action: {
                                scroller.rows[index] = $0
                            }
                            #endif
                            .contentShape(Rectangle())
                            // VoiceOver: a timed line is a button that jumps the song there.
                            .accessibilityAddTraits(lyrics.isSynced && line.timeMs != nil ? .isButton : [])
                            .accessibilityHint(lyrics.isSynced && line.timeMs != nil ? "Plays from this line" : "")
                            .onTapGesture {
                                if let ms = line.timeMs, lyrics.isSynced {
                                    userScrollingUntil = .distantPast
                                    player.seek(to: Double(LyricsOffset.seekTarget(lineTimeMs: ms, offsetMs: offset)) / 1000)
                                }
                            }
                    }
                    Text("Lyrics: \(lyrics.source)").font(.inter(12, .medium)).opacity(0.5).padding(.top, 20)
                }
                .padding(.top, 24)
                .padding(.bottom, 200)
                #if os(macOS)
                .coordinateSpace(.named(LyricScroller.space))
                .background(LyricScrollProbe(scroller: scroller))
                #endif
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10).onChanged { _ in
                    userScrollingUntil = Date().addingTimeInterval(4.0)
                }
            )
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onChange(of: clock.scrollTarget) { _, target in
                guard let target, lyrics.isSynced, Date() >= userScrollingUntil else { return }
                // The move takes the run-up, easing out as the line lands.
                #if os(macOS)
                scroller.scroll(to: target, over: Double(clock.leadMs) / 1000)
                #else
                withAnimation(.timingCurve(0.2, 0, 0, 1, duration: Double(clock.leadMs) / 1000)) {
                    proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.2))
                }
                #endif
            }
            .onAppear {
                clock.lines = lyrics.lines
                clock.offsetMs = offset
                clock.start()
                // Keep the screen awake while the lyrics are open.
                UIApplication.shared.isIdleTimerDisabled = true
                #if os(macOS)
                scroller.onUserScroll = { userScrollingUntil = Date().addingTimeInterval(4.0) }
                clock.addListener(scroller)
                if let target = clock.scrollTarget { scroller.scroll(to: target, over: 0) }
                #else
                if let target = clock.scrollTarget { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.2)) }
                #endif
            }
            .onDisappear {
                clock.stop()
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .onChange(of: lyrics) { _, new in clock.lines = new.lines }
            .onChange(of: offset) { _, new in clock.offsetMs = new }
        }
    }
}

private struct LyricLineView: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let clock: LyricFrameClock
    var distance: Int = 0
    let synced: Bool
    let romanization: String?
    let translation: String?
    let offset: Int
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var alignment: HorizontalAlignment { line.alignment == .end ? .trailing : .leading }
    private var frameAlignment: Alignment { line.alignment == .end ? .trailing : .leading }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            if line.isGap {
                BreathingDots(active: isActive)
            } else if synced {
                // BitChord's sweep: the sung part lit, words rising as they land, held notes
                // swelling letter by letter. Translation and romanization follow the line's timing.
                let size = CGFloat(settings.lyricsTextSize)
                let lead = SweepLine(line)
                voice(lead, typeface: .lead(size), glow: isActive ? 0.62 : 0, feather: isActive)
                if let background = line.background, !background.text.isEmpty {
                    voice(SweepLine(timeMs: background.words.first?.startMs ?? lead.timeMs, text: background.text.withoutParentheses,
                                    words: background.words.map { $0.withoutParentheses }), typeface: .backing(size), glow: 0, feather: isActive)
                        .opacity(0.72)
                }
                if let romanization, romanization != line.text {
                    voice(SweepLine(timeMs: lead.timeMs, text: romanization, timing: lead), typeface: .sub(size),
                          glow: 0, feather: isActive, particles: true)
                        .opacity(0.85)
                        .transition(.opacity.combined(with: .offset(y: -12)))
                }
                if let translation, translation != line.text {
                    voice(SweepLine(timeMs: lead.timeMs, text: translation, timing: lead), typeface: .sub(size),
                          glow: 0, feather: isActive, particles: true)
                        .opacity(0.85)
                        .transition(.opacity.combined(with: .offset(y: -12)))
                }
            } else {
                Text(line.text.withoutParentheses)
                    .font(.inter(settings.lyricsTextSize, .bold))
                    .tracking(-0.4)
                    .lineSpacing(settings.lyricsTextSize * 0.2)
                if let background = line.background {
                    Text(background.text.withoutParentheses)
                        .font(.inter(settings.lyricsTextSize * 0.68, .semibold))
                        .opacity(0.82)
                }
                if let romanization {
                    Text(romanization)
                        .font(.inter(settings.lyricsTextSize * 0.56, .medium))
                        .opacity(0.68)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let translation {
                    Text(translation)
                        .font(.inter(settings.lyricsTextSize * 0.59, .semibold))
                        .opacity(0.78)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.easeInOut(duration: 0.28), value: romanization != nil)
        .animation(.easeInOut(duration: 0.28), value: translation != nil)
        .multilineTextAlignment(line.alignment == .end ? .trailing : .leading)
        .opacity(synced ? (isActive ? 1.0 : falloff[min(distance, falloff.count - 1)]) : 0.95)
        .blur(radius: synced && !isActive ? blur[min(distance, blur.count - 1)] : 0)
        .scaleEffect(isActive || !synced ? 1.0 : 0.98, anchor: line.alignment == .end ? .trailing : .leading)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: isActive)
        .animation(.easeInOut(duration: 0.35), value: distance)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    /// BitChord's falloff, the pair to its dimmed unsung tail (`LyricRowStyle`).
    private let falloff: [Double] = [1, 0.8, 0.7, 0.58, 0.46]
    private let blur: [CGFloat] = [0, 1, 1, 1.7, 2.4]

    /// One voice drawn by the sweep. The view keeps 10 pt inside for the bloom and the lift, and
    /// the negative padding hands that back so the words line up with everything else.
    private func voice(_ sweep: SweepLine, typeface: LyricTypeface, glow: CGFloat, feather: Bool,
                       particles: Bool = false) -> some View {
        let room: CGFloat = 10
        // Word-synced voices sweep and keep their tail dim until the line is behind; the rest
        // light whole once the line starts (BitChord's tailAlpha / litAlpha).
        let dim = sweep.sweeps ? (isPast ? 1 : unsung) : (isPast || isActive ? 1 : unsung)
        return LyricVoice(line: sweep,
                          style: LyricVoiceStyle(typeface: typeface, alignEnd: line.alignment == .end, room: room,
                                                 sweeps: sweep.sweeps, rises: !reduceMotion, feather: feather),
                          dimAlpha: dim, glowAlpha: glow, clock: clock,
                          particleTrigger: particles ? 1 : 0, reduceMotion: reduceMotion)
            .padding(-room)
    }
    /// Words not yet reached (`UNSUNG_ALPHA`).
    private let unsung = 0.45

}

/// The line being sung, filled smoothly: each character fades from dim to
/// bright as the singer reaches it, so the fill glides instead of stepping.
/// Only this view reads the per-frame clock.
private struct KaraokeLine: View {
    let line: LyricLine
    let clock: LyricFrameClock
    let size: Double
    let unsung: Double
    let alignment: HorizontalAlignment

    var body: some View {
        let ms = clock.ms
        VStack(alignment: alignment, spacing: 4) {
            karaoke(line.words, at: ms, size: size)
                .lineSpacing(size * 0.2)
            if let background = line.background {
                karaoke(background.words, at: ms, size: size * 0.62)
                    .lineSpacing(size * 0.14)
            }
        }
    }

    private func karaoke(_ words: [LyricWord], at ms: Int, size: Double) -> Text {
        var text = Text("")
        for (index, word) in words.enumerated() {
            let sung = word.charsSung(at: ms)
            let characters = Array(word.text)
            let count = max(characters.count, 1)
            let progress = min(max(sung / Double(count), 0), 1)
            // Apple Music / Android-style subtle upward float as each word is sung.
            let lift: CGFloat = progress > 0 && progress < 1
                ? CGFloat(sin(progress * .pi)) * 2.5
                : (progress >= 1 ? 0.6 : 0)

            let full = Int(sung.rounded(.down))
            if full > 0 {
                text = text + Text(String(characters.prefix(full)))
                    .foregroundColor(.white)
                    .baselineOffset(lift)
            }
            if full < characters.count {
                let partial = sung - Double(full)
                text = text + Text(String(characters[full]))
                    .foregroundColor(.white.opacity(unsung + (1 - unsung) * partial))
                    .baselineOffset(lift)
                if full + 1 < characters.count {
                    text = text + Text(String(characters[(full + 1)...]))
                        .foregroundColor(.white.opacity(unsung))
                        .baselineOffset(lift * 0.4)
                }
            }
            if index < words.count - 1 { text = text + Text(" ") }
        }
        return text.font(.inter(size, .bold)).tracking(-0.4)
    }
}

/// Three dots that breathe through an instrumental break.
private struct BreathingDots: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 8) {
                ForEach(0..<3) { i in
                    let wave = 0.5 + 0.5 * sin(t * 3.2 - Double(i) * 0.7)
                    Circle()
                        .frame(width: 10, height: 10)
                        .scaleEffect(active ? 0.78 + 0.34 * wave : 0.85)
                        .opacity(active ? 0.35 + 0.65 * wave : 0.45)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

