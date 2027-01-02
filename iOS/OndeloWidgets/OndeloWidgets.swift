import AppIntents
import SwiftUI
import WidgetKit

@main
struct SonoraWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
    }
}

struct NowPlayingEntry: TimelineEntry {
    var date: Date
    var snapshot: NowPlayingSnapshot?
    var artwork: UIImage?
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(
            date: Date(),
            snapshot: NowPlayingSnapshot(
                videoId: "",
                title: "Song title",
                artist: "Artist",
                isPlaying: true,
                elapsed: 60,
                duration: 200,
                updated: Date(),
                tint: "4B5260",
                upNext: [
                    QueueItemSnapshot(videoId: "p1", title: "Up Next Track", artist: "Artist"),
                    QueueItemSnapshot(videoId: "p2", title: "Second Track", artist: "Artist"),
                    QueueItemSnapshot(videoId: "p3", title: "Third Track", artist: "Artist"),
                    QueueItemSnapshot(videoId: "p4", title: "Fourth Track", artist: "Artist"),
                ]
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> NowPlayingEntry {
        let artwork = SharedStore.artworkURL.flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
        return NowPlayingEntry(date: Date(), snapshot: SharedStore.read(), artwork: artwork)
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlaying", provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("What Ondelo is playing, with controls and queue.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
                            .accessoryRectangular, .accessoryCircular])
        .contentMarginsDisabled()
    }
}

struct NowPlayingWidgetView: View {
    var entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private var tint: Color {
        guard let hex = entry.snapshot?.tint, let value = UInt32(hex, radix: 16) else {
            return Color(red: 0.24, green: 0.26, blue: 0.32)
        }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    private var titleText: String { entry.snapshot?.title ?? "Nothing playing" }
    private var artistText: String { entry.snapshot?.artist ?? "Open Ondelo to start" }
    private var isPlaying: Bool { entry.snapshot?.isPlaying == true }
    private var upNext: [QueueItemSnapshot] { entry.snapshot?.upNext ?? [] }

    private var progress: Double {
        guard let snap = entry.snapshot, snap.duration > 0 else { return 0 }
        return min(max(snap.elapsed / snap.duration, 0), 1)
    }

    private var adaptiveBackground: some View {
        LinearGradient(
            colors: [
                tint.opacity(0.92),
                tint.opacity(0.55),
                Color(red: 0.08, green: 0.08, blue: 0.11),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        content
            .containerBackground(for: .widget) {
                switch family {
                case .accessoryCircular, .accessoryRectangular:
                    Color.clear
                default:
                    adaptiveBackground
                }
            }
            .widgetURL(URL(string: "ondelo://nowplaying"))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.snapshot?.title ?? "Ondelo")
                    .font(.headline)
                    .lineLimit(1)
                Text(entry.snapshot?.artist ?? "Nothing playing")
                    .font(.caption)
                    .lineLimit(1)
            }

        case .systemSmall:
            smallView

        case .systemMedium:
            mediumView

        case .systemLarge:
            largeView

        case .systemExtraLarge:
            extraLargeView

        default:
            smallView
        }
    }

    // MARK: - Style B · Small (2×2)

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                artworkThumb(size: 58, cornerRadius: 11)
                Spacer()
                Button(intent: TogglePlaybackIntent()) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
            }
            Spacer(minLength: 8)
            Text(titleText)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(artistText)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .padding(.top, 1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Style B · Medium (4×2)

    private var mediumView: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                artworkThumb(size: 74, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NOW PLAYING")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.62))
                    Text(titleText)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(artistText)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 10)
            HStack(spacing: 16) {
                progressBar
                transportButtons(iconSize: 15, playSize: 18, spacing: 20)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Style B · Large (4×4)

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                artworkThumb(size: 74, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(titleText)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(artistText)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                    progressBar
                        .padding(.top, 5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            transportButtons(iconSize: 18, playSize: 22, spacing: 50)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)

            Text("UP NEXT")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.55))

            queueList(limit: 4)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Style B · Extra Large (8×4 iPadOS)

    private var extraLargeView: some View {
        HStack(alignment: .top, spacing: 22) {
            // Left column: centered artwork + track info + progress + 50pt-spaced controls
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                artworkThumb(size: 176, cornerRadius: 16)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 14)
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(titleText)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(artistText)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                    progressBar
                    transportButtons(iconSize: 18, playSize: 22, spacing: 50)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 290)
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(width: 0.75)

            // Right column: Up Next queue
            VStack(alignment: .leading, spacing: 6) {
                Text("UP NEXT")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.bottom, 4)
                queueList(limit: 5)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Shared Components

    private func artworkThumb(size: CGFloat, cornerRadius: CGFloat) -> some View {
        Group {
            if let image = entry.artwork {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [tint.opacity(0.95), Color(red: 0.14, green: 0.14, blue: 0.18)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.32, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.38), radius: 12, y: 6)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.22))
                Capsule()
                    .fill(.white)
                    .frame(width: max(0, geo.size.width * progress))
            }
        }
        .frame(height: 3)
    }

    private func transportButtons(iconSize: CGFloat, playSize: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button(intent: PreviousTrackIntent()) {
                Image(systemName: "backward.fill")
                    .font(.system(size: iconSize, weight: .semibold))
            }
            .accessibilityLabel("Previous")

            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize, weight: .semibold))
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            Button(intent: NextTrackIntent()) {
                Image(systemName: "forward.fill")
                    .font(.system(size: iconSize, weight: .semibold))
            }
            .accessibilityLabel("Next")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func queueList(limit: Int) -> some View {
        let items = Array(upNext.prefix(limit))
        if items.isEmpty {
            Text("Nothing queued up next")
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.48))
                .padding(.top, 8)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle()
                            .fill(.white.opacity(0.1))
                            .frame(height: 0.5)
                    }
                    HStack(spacing: 11) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.white.opacity(0.12))
                            .frame(width: 34, height: 34)
                            .overlay {
                                Image(systemName: "music.note")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }
}
