import AVKit
import SwiftUI

// Pieces of the full player that the iPhone and Mac layouts share.

// MARK: - Backdrop

/// Android's mesh backdrop: the artwork's colours, muted, top to bottom.
struct PlayerBackdrop: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let colours = settings.accentFromArtwork ? player.palette.backdrop : ArtworkPalette.fallback.backdrop
        ZStack {
            LinearGradient(colors: colours, startPoint: .top, endPoint: .bottom)
            if settings.animatedBackground {
                AnimatedBackdrop(colours: colours.map { $0.blended(with: .white, 0.12) }, playing: player.isPlaying)
                    .opacity(0.8)
            } else {
                GeometryReader { geo in
                    ZStack {
                        Circle().fill(colours[0].blended(with: .white, 0.1))
                            .frame(width: geo.size.width * 1.2)
                            .position(x: geo.size.width * 0.15, y: geo.size.height * 0.12)
                        Circle().fill(colours[1].blended(with: .white, 0.08))
                            .frame(width: geo.size.width * 1.1)
                            .position(x: geo.size.width * 0.9, y: geo.size.height * 0.55)
                    }
                    .blur(radius: 90)
                }
            }
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.25)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: player.palette)
    }
}

/// The player's backdrop: low-GPU seam-flipped artwork mesh shared across
/// Artwork, Lyrics, and Queue panes. Updates live from animated artwork video.
struct LiveArtworkBackdrop: View {
    var seam: CGFloat = 0
    var liveMesh: LiveMeshSource? = nil
    var videoURL: URL? = nil
    var isPlaying: Bool = true
    var sampleVideoDirectly: Bool = false
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PlayerMeshBackdrop(
            url: player.currentSong?.artwork(720),
            localFile: player.currentSong?.offlineArtwork,
            seam: seam,
            liveMesh: liveMesh?.mesh
        )
        .background {
            #if os(iOS)
            if sampleVideoDirectly, isPlaying, !reduceMotion, let videoURL, let liveMesh {
                HeadlessMeshVideoSampler(url: videoURL, liveMesh: liveMesh)
            }
            #endif
        }
        .allowsHitTesting(false)
    }
}

#if os(iOS)
/// Headless HLS video sampler (no `AVPlayerLayer`) used when Lyrics or Queue is open
/// so the seam mesh continues tracking the animated cover art's colours.
private struct HeadlessMeshVideoSampler: View {
    let url: URL
    let liveMesh: LiveMeshSource

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: url) {
                let item = AVPlayerItem(url: url)
                let queue = AVQueuePlayer()
                queue.isMuted = true
                queue.actionAtItemEnd = .none
                queue.preventsDisplaySleepDuringVideoPlayback = false
                let looper = AVPlayerLooper(player: queue, templateItem: item)
                let outputs = NSMapTable<AVPlayerItem, AVPlayerItemVideoOutput>.weakToStrongObjects()
                queue.play()
                defer {
                    queue.pause()
                    looper.disableLooping()
                }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(LoopingHLSPlayerView.sampleEvery))
                    guard !Task.isCancelled, queue.rate > 0, let current = queue.currentItem else { continue }
                    guard let output = outputs.object(forKey: current) else {
                        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                        current.add(output)
                        outputs.setObject(output, forKey: current)
                        continue
                    }
                    let time = current.currentTime()
                    guard output.hasNewPixelBuffer(forItemTime: time),
                          let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { continue }
                    liveMesh.show(frame: frame)
                }
            }
    }
}
#endif

/// The song's title and artist in a glass pill, over lyrics and the queue.
struct TitlePill: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        if let song = player.currentSong {
            VStack(spacing: 0) {
                Text(song.title).font(.inter(16, .bold)).lineLimit(1)
                Text(song.artist).font(.inter(13, .medium)).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .glass(Capsule(), tint: .white.opacity(0.08))
            .frame(maxWidth: 280)
            .frame(height: 60)
            .contextMenu { SongMenuItems(song: song) }
        }
    }
}

/// Android's `CircleGlyphContainer`: a 42pt glass disc, brighter while on.
struct GlassDiscButton: View {
    var systemImage: String? = nil
    var text: String? = nil
    var active: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 17, weight: .semibold))
                } else if let text {
                    Text(text).font(.inter(text.count > 2 ? 12 : 16, .bold)).tracking(text.count > 2 ? -0.5 : 0)
                }
            }
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .glass(Circle(), tint: .white.opacity(active ? 0.28 : 0.06))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: active)
        .sensoryFeedback(.selection, trigger: active)
    }
}

/// The mic: sing mode on and off, with the separation's progress around it
/// (Android `VocalSeparationToggleButton`).
struct SingDiscButton: View {
    let song: Song
    private var separator: VocalSeparator { VocalSeparator.shared }

    var body: some View {
        let phase = separator.phase(for: song.videoId)
        Button { separator.toggle(song) } label: {
            ZStack {
                switch phase {
                case .working(let progress):
                    Circle().stroke(.white.opacity(0.22), lineWidth: 1.7).frame(width: 16, height: 16)
                    Circle().trim(from: 0, to: max(progress, 0.04))
                        .stroke(.white, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 16, height: 16)
                        .animation(.linear(duration: 0.3), value: progress)
                case .failed:
                    Image(systemName: "mic.fill").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xFF8A80))
                default:
                    Image(systemName: "mic.fill").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 42, height: 42)
            .glass(Circle(), tint: .white.opacity(phase == .active || isWorking(phase) ? 0.28 : 0.06))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(phase == .active ? "Disable vocal separation"
                            : isWorking(phase) ? "Cancel vocal separation" : "Separate vocals")
        .sensoryFeedback(.selection, trigger: phase == .active)
    }

    private func isWorking(_ phase: VocalSeparator.Phase) -> Bool {
        if case .working = phase { return true }
        return false
    }
}

/// "Vocals ——— 0%": shown under the lyrics while sing mode is on
/// (Android `VocalLevelSliderBar`).
struct VocalLevelBar: View {
    let videoId: String
    @State private var dragging = false

    var body: some View {
        let separator = VocalSeparator.shared
        if separator.phase(for: videoId) == .active {
            HStack(spacing: 10) {
                Text("Vocals").type(.labelMedium).foregroundStyle(.white.opacity(0.78))
                GeometryReader { geo in
                    let height: CGFloat = dragging ? 10 : 6
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.24))
                        Capsule().fill(.white.opacity(0.92))
                            .frame(width: max(height, geo.size.width * separator.vocalGain))
                    }
                    .frame(height: height)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            separator.vocalGain = min(max(value.location.x / geo.size.width, 0), 1)
                        }
                        .onEnded { _ in dragging = false })
                    .animation(.spring(duration: 0.25), value: dragging)
                }
                .frame(height: 24)
                .accessibilityElement()
                .accessibilityLabel("Vocals level")
                .accessibilityValue("\(Int(separator.vocalGain * 100))%")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 0.1 : -0.1
                    separator.vocalGain = min(max(separator.vocalGain + step, 0), 1)
                }
                Text("\(Int(separator.vocalGain * 100))%").type(.labelMedium).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(.top, 6)
            .padding(.bottom, 2)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

/// Sleep timer under the ⋯ menu (matching Android `SongActionsMenu`).
struct PlayerExtrasMenu: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Menu {
            if player.sleepTimerEnd != nil || player.sleepAfterCurrentSong {
                Button("Turn Off Timer", role: .destructive) { player.cancelSleepTimer() }
            }
            ForEach([5, 15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(minutes: minutes) }
            }
            Button("End of song") { player.sleepAfterSong() }
        } label: {
            Label(player.sleepTimerEnd.map { "Sleep Timer · \(Int(max(0, $0.timeIntervalSinceNow) / 60) + 1) min" } ?? "Sleep Timer",
                  systemImage: "moon.zzz")
        }
    }
}

// MARK: - Scrubber

/// A thick rounded bar that grows under the finger, the times under its
/// ends and the stream's quality between them (Android `PlayerScrubber`).
struct PlayerScrubber: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var dragging = false
    @State private var value: Double = 0

    private var accent: Color {
        settings.accentFromArtwork ? player.palette.accent : .white.opacity(0.92)
    }

    var body: some View {
        let duration = max(player.duration, 1)
        let shown = dragging ? value : min(player.currentTime, duration)
        VStack(spacing: 6) {
            GeometryReader { geo in
                let fraction = CGFloat(shown / duration)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.26))
                    Capsule().fill(.white.opacity(0.92))
                        .frame(width: max(0, min(geo.size.width, geo.size.width * fraction)))
                }
                .frame(height: dragging ? 12 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            player.isScrubbing = true
                        }
                        value = Double(max(0, min(1, drag.location.x / geo.size.width))) * duration
                    }
                    .onEnded { _ in
                        player.seek(to: value)
                        player.isScrubbing = false
                        dragging = false
                    })
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragging)
            }
            .frame(height: 22)
            // VoiceOver: a slider. Swipe up or down to move 10 seconds.
            .accessibilityElement()
            .accessibilityLabel("Song position")
            .accessibilityValue("\(format(shown)) of \(format(duration))")
            .accessibilityAdjustableAction { direction in
                let step: Double = direction == .increment ? 10 : -10
                player.seek(to: min(max(player.currentTime + step, 0), duration))
            }
            ZStack {
                HStack {
                    Text(format(shown))
                    Spacer()
                    Text("-" + format(max(0, duration - shown)))
                }
                .font(.inter(12, .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                QualityLabel()
            }
            .offset(y: -4)
        }
    }

    private func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// What the stream is, between the times: its codec and rate.
struct QualityLabel: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if let label {
            Text(label)
            .font(.inter(12.5, .medium))
            .foregroundStyle(.white.opacity(0.6))
            .help(player.audioFormat?.detail ?? "")
            .padding(.top, 18)
        }
    }

    private var label: String? { player.audioFormat?.badge }
}

// MARK: - Queue

/// Up next under the title pill (Android `InlineQueue`): what you queued,
/// then AutoPlay's picks, each row with a handle to drag.
struct QueuePanel: View {
    /// Off where the panel around it already has a title.
    var titled = true
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        let upNext = Array(player.upNext)
        let userItems = upNext.filter { $0.tier == .user }
        let contextItems = upNext.filter { $0.tier == .context }
        let autoplay = upNext.filter { $0.tier == .autoplay }
        let contextOffset = userItems.count
        let autoplayOffset = userItems.count + contextItems.count

        List {
            HStack {
                if titled {
                    Text("Queue").font(.inter(22, .bold))
                } else {
                    Text("\(upNext.count) songs").font(.inter(14)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                if !upNext.isEmpty {
                    Button("Clear") { player.clearUpNext() }.buttonStyle(.plain).font(.inter(16, .semibold)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .plainRow()

            if !userItems.isEmpty {
                Text("Next in queue")
                    .font(.inter(14, .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 6, trailing: 0))
                    .plainRow()
                ForEach(userItems) { row($0) }
                    .onMove { player.moveUpNext(from: $0, to: $1) }
            }

            if !contextItems.isEmpty {
                Text("Next from \(player.queueSource ?? "Queue")")
                    .font(.inter(14, .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .listRowInsets(EdgeInsets(top: 14, leading: 0, bottom: 6, trailing: 0))
                    .plainRow()
                ForEach(contextItems) { row($0) }
                    .onMove { source, destination in
                        player.moveUpNext(from: IndexSet(source.map { $0 + contextOffset }), to: destination + contextOffset)
                    }
            }

            HStack(spacing: 14) {
                Image(systemName: "infinity").font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(settings.autoplay ? .white : .white.opacity(0.4))
                VStack(alignment: .leading, spacing: 1) {
                    Text("AutoPlay").font(.inter(17, .semibold))
                    Text("Similar music, selected to play next").font(.inter(14)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button { navigation.playlistPickerSongs = autoplay.map(\.song) } label: {
                    Image(systemName: "text.badge.plus").font(.system(size: 18, weight: .semibold))
                }
                .accessibilityLabel("Add AutoPlay songs to a playlist")
                .buttonStyle(.plain)
                .disabled(autoplay.isEmpty)
            }
            .contentShape(Rectangle())
            .onTapGesture { settings.autoplay.toggle() }
            // VoiceOver: AutoPlay reads as an on/off switch.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(settings.autoplay ? "On" : "Off")
            .accessibilityAction(named: "Turn AutoPlay \(settings.autoplay ? "off" : "on")") { settings.autoplay.toggle() }
            .listRowInsets(EdgeInsets(top: 14, leading: 0, bottom: 10, trailing: 0))
            .plainRow()
            ForEach(autoplay) { row($0) }
                .onMove { source, destination in
                    player.moveUpNext(from: IndexSet(source.map { $0 + autoplayOffset }), to: destination + autoplayOffset)
                }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }

    private func row(_ item: QueueItem) -> some View {
        HStack(spacing: 14) {
            ArtworkView(url: item.song.artwork(120), localFile: item.song.offlineArtwork, cornerRadius: 6)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.song.title).font(.inter(17, .semibold)).lineLimit(1)
                Text(item.song.artist).font(.inter(15)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { player.jump(to: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays this song")
        .accessibilityAction { player.jump(to: item) }
        .contextMenu {
            Button(role: .destructive) { player.removeFromQueue(item) } label: { Label("Remove", systemImage: "minus.circle") }
            SongMenuItems(song: item.song)
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
        .plainRow()
    }
}

extension View {
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

// MARK: - Shared pieces

/// One button for repeat, shuffle and autoplay; its symbol shows what's on.
struct RepeatMenu: View {
    var size: CGFloat = 21
    /// In the text colour rather than the artwork's, away from the player's backdrop.
    var plain = false
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    private var box: CGFloat { size * 16 / 7 }

    private var accent: Color { plain ? .primary : player.palette.accent }

    var body: some View {
        let active = player.repeatMode != .off || player.shuffleEnabled || settings.autoplay
        let iconTint = active ? accent : .primary.opacity(plain ? 0.6 : 0.86)
        return Menu {
            #if os(macOS)
            // All of it at one level: a Mac menu has room, and a submenu is another step.
            Section("Repeat") {
                repeatChoice("Off", .off)
                repeatChoice("All", .all)
                repeatChoice("One", .one)
            }
            Divider()
            Toggle("Shuffle", isOn: Binding(get: { player.shuffleEnabled }, set: { player.shuffleEnabled = $0 }))
            Toggle("Autoplay", isOn: Binding(get: { settings.autoplay }, set: { settings.autoplay = $0 }))
            #else
            Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: { player.repeatMode = $0 })) {
                Text("Repeat Off").tag(RepeatMode.off)
                Text("Repeat All").tag(RepeatMode.all)
                Text("Repeat One").tag(RepeatMode.one)
            }
            Toggle(isOn: Binding(get: { player.shuffleEnabled }, set: { player.shuffleEnabled = $0 })) {
                Label("Shuffle", systemImage: "shuffle")
            }
            Toggle(isOn: Binding(get: { settings.autoplay }, set: { settings.autoplay = $0 })) {
                Label("Autoplay", systemImage: "infinity")
            }
            #endif
        } label: {
            let activeSymbols: [String] = {
                var list: [String] = []
                if player.shuffleEnabled { list.append("shuffle") }
                switch player.repeatMode {
                case .one: list.append("repeat.1")
                case .all: list.append("repeat")
                case .off: break
                }
                if settings.autoplay && player.repeatMode != .one && list.count < 2 {
                    list.append("infinity")
                }
                return list
            }()
            let isMulti = activeSymbols.count >= 2
            let hasActive = !activeSymbols.isEmpty
            let glyphSize = isMulti ? max(size - 3, 14) : size
            let pillFill: Color = isMulti
                ? (plain ? Color.primary.opacity(0.16) : Color.white.opacity(0.22))
                : hasActive
                    ? (plain ? Color.primary.opacity(0.10) : Color.white.opacity(0.14))
                    : .clear
            let pillRim: Color = isMulti
                ? (plain ? Color.primary.opacity(0.26) : Color.white.opacity(0.32))
                : hasActive
                    ? (plain ? Color.primary.opacity(0.18) : Color.white.opacity(0.22))
                    : .clear

            HStack(spacing: 7) {
                if activeSymbols.isEmpty {
                    Image(systemName: "repeat")
                        .font(.system(size: glyphSize, weight: .semibold))
                        .foregroundStyle(iconTint)
                } else {
                    ForEach(Array(activeSymbols.enumerated()), id: \.offset) { idx, sym in
                        if idx > 0 {
                            Rectangle()
                                .fill(plain ? Color.primary.opacity(0.22) : Color.white.opacity(0.24))
                                .frame(width: 1, height: 12)
                        }
                        Image(systemName: sym)
                            .font(.system(size: glyphSize, weight: .semibold))
                            .foregroundStyle(plain ? Color.primary : Color.white)
                    }
                }
            }
            .frame(minWidth: box, minHeight: max(size + 14, 34))
            .padding(.horizontal, isMulti ? 11 : 8)
            .background(pillFill, in: Capsule())
            .overlay(Capsule().strokeBorder(pillRim, lineWidth: 1))
            .animation(.easeInOut(duration: 0.2), value: activeSymbols)
        }
        .tint(.white)
        .customLabelMenu()
        .help("Repeat, Shuffle and Autoplay")
        .accessibilityLabel("Repeat, Shuffle and Autoplay")
    }

    #if os(macOS)
    private func repeatChoice(_ title: LocalizedStringKey, _ mode: RepeatMode) -> some View {
        Toggle(title, isOn: Binding(get: { player.repeatMode == mode }, set: { _ in player.repeatMode = mode }))
    }
    #endif
}

struct SleepTimerMenu: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Menu {
            if player.sleepTimerEnd != nil || player.sleepAfterCurrentSong {
                Button("Turn Off Timer", role: .destructive) { player.cancelSleepTimer() }
            }
            ForEach([5, 15, 30, 45, 60, 90], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(minutes: minutes) }
            }
            Button("End of song") { player.sleepAfterSong() }
        } label: {
            Image(systemName: player.sleepAfterCurrentSong || player.sleepTimerEnd != nil ? "moon.fill" : "moon.zzz")
                .frame(width: 36, height: 36)
        }
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(player.sleepAfterCurrentSong || player.sleepTimerEnd != nil ? "On" : "Off")
        .customLabelMenu()
    }
}

#if os(iOS)
/// The system AirPlay / Bluetooth output picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.86)
        view.activeTintColor = UIColor(Color(hex: 0xF4A37B))
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

/// Soft blobs of the artwork's colours drifting behind Now Playing.
struct AnimatedBackdrop: View {
    var colours: [Color]
    var playing: Bool
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { context in
            let t = context.date.timeIntervalSince(start)
            Canvas { canvas, size in
                let palette = colours.isEmpty ? [Color.sonoraAccent] : colours
                let radius = max(size.width, size.height) * 0.6
                for index in 0..<5 {
                    let phase = Double(index) * 1.7
                    let x = size.width * (0.5 + 0.4 * sin(t * 0.13 + phase))
                    let y = size.height * (0.5 + 0.4 * cos(t * 0.11 + phase * 1.3))
                    let rect = CGRect(x: x - radius / 2, y: y - radius / 2, width: radius, height: radius)
                    canvas.fill(Ellipse().path(in: rect), with: .color(palette[index % palette.count].opacity(0.55)))
                }
            }
            .blur(radius: 70)
        }
    }
}
