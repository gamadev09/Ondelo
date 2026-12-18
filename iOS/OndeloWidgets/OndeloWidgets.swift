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
        NowPlayingEntry(date: Date(), snapshot: NowPlayingSnapshot(videoId: "", title: "Song title", artist: "Artist",
                                                                   isPlaying: true, elapsed: 60, duration: 200,
                                                                   updated: Date(), tint: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        // The app reloads the widget when the song or play state changes.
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
        .description("What Sonora is playing, with controls.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

struct NowPlayingWidgetView: View {
    var entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private var tint: Color {
        guard let hex = entry.snapshot?.tint, let value = UInt32(hex, radix: 16) else { return Color(red: 0.98, green: 0.18, blue: 0.28) }
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }

    var body: some View {
        content
            .containerBackground(for: .widget) {
                LinearGradient(colors: [tint.opacity(0.9), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .widgetURL(URL(string: "sonora://nowplaying"))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: entry.snapshot?.isPlaying == true ? "pause.fill" : "play.fill").font(.title2)
            }
            .buttonStyle(.plain)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text(entry.snapshot?.title ?? "Sonora").font(.headline).lineLimit(1)
                Text(entry.snapshot?.artist ?? "Nothing playing").font(.caption).lineLimit(1)
            }
        case .systemMedium:
            HStack(spacing: 14) {
                artwork.frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 4) {
                    titles
                    Spacer()
                    HStack(spacing: 22) {
                        Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }
                            .accessibilityLabel("Previous")
                        Button(intent: TogglePlaybackIntent()) {
                            Image(systemName: entry.snapshot?.isPlaying == true ? "pause.fill" : "play.fill").font(.title2)
                        }
                        .accessibilityLabel(entry.snapshot?.isPlaying == true ? "Pause" : "Play")
                        Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }
                            .accessibilityLabel("Next")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
                Spacer(minLength: 0)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    artwork.frame(width: 64, height: 64)
                    Spacer()
                    Button(intent: TogglePlaybackIntent()) {
                        Image(systemName: entry.snapshot?.isPlaying == true ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 30))
                    }
                    .accessibilityLabel(entry.snapshot?.isPlaying == true ? "Pause" : "Play")
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
                Spacer(minLength: 0)
                titles
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.snapshot?.title ?? "Nothing playing").font(.headline).lineLimit(2).foregroundStyle(.white)
            Text(entry.snapshot?.artist ?? "Open Sonora to start").font(.caption).lineLimit(1).foregroundStyle(.white.opacity(0.75))
        }
    }

    @ViewBuilder private var artwork: some View {
        if let image = entry.artwork {
            Image(uiImage: image).resizable().scaledToFill().clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.15))
                .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.6)))
        }
    }
}
