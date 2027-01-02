import SwiftUI

/// "Top Picks for You" (Android `TopPicksShelf`): tall 3:4 cards, 60% of the
/// row wide so the next one shows, each with an eyebrow, a title and a line.
struct TopPicksShelf: View {
    var picks: [TopPick]
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: String(localized: "Top Picks for You"))
            if horizontalSizeClass == .regular && picks.count <= 4 {
                HStack(spacing: 14) {
                    ForEach(picks) { pick in
                        TopPickCard(pick: pick)
                            .aspectRatio(0.75, contentMode: .fit)
                    }
                }
                .padding(.horizontal, pageGutter)
            } else {
                GeometryReader { geo in
                    let width = min(geo.size.width * 0.6, 280)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(picks) { pick in
                                TopPickCard(pick: pick).frame(width: width, height: width / 0.75)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, pageGutter)
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollIndicators(.hidden)
                    .runsUnderPanel()
                }
                .frame(height: min(UIScreen.main.bounds.width * 0.6, 280) / 0.75)
            }
        }
        .padding(.bottom, 26)
    }
}

private struct TopPickCard: View {
    var pick: TopPick
    @Environment(PlayerController.self) private var player
    @Environment(NavigationModel.self) private var navigation
    @Environment(AuthStore.self) private var auth

    var body: some View {
        Button(action: open) {
            ZStack(alignment: .bottomLeading) {
                art
                caption
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Art

    @ViewBuilder private var art: some View {
        switch pick.kind {
        case .latestRelease, .newReleaseMix:
            ReleaseArt(url: pick.images.first)
        case .featuredArtist:
            ZStack {
                ArtworkView(url: Artwork.cropped(pick.images.first, width: 600, height: 800), cornerRadius: 0)
                LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.7), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        case .artistAndSimilar:
            let palette = CollagePalette.for(pick.artistName ?? pick.title)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [palette.top, palette.bottom], startPoint: .top, endPoint: .bottom)
                    ForEach(Array(collageSlots(pick.images.count).enumerated()), id: \.offset) { index, slot in
                        let d = geo.size.width * slot.d
                        ArtworkView(url: Artwork.url(pick.images[index], size: d > geo.size.width / 2 ? 600 : 300), circle: true)
                            .background(Circle().fill(.black.opacity(0.18)))
                            .frame(width: d, height: d)
                            .position(x: geo.size.width * slot.x, y: geo.size.height * slot.y)
                    }
                }
            }
        case .personalStation:
            ZStack {
                LinearGradient(stops: [.init(color: Color(hex: 0xF7334F), location: 0), .init(color: Color(hex: 0xFA6094), location: 0.38),
                                       .init(color: Color(hex: 0xF02A4A), location: 0.75), .init(color: Color(hex: 0xEE213D), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                Chevrons(colours: [Color(hex: 0xFFB3C1), Color(hex: 0xFF7E9A), Color(hex: 0xC8102E)])
            }
        case .discoveryStation:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x3A2496), Color(hex: 0x2F4FB0), Color(hex: 0x27988A)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Chevrons(colours: [Color(hex: 0x8F7BFF), Color(hex: 0x4FA3FF), Color(hex: 0x3BD1B5)])
            }
        case .mood:
            let mood = pick.mood ?? .feelGood
            ZStack {
                LinearGradient(colors: [mood.colours.deep, mood.colours.light], startPoint: .bottomLeading, endPoint: .topTrailing)
                Image(systemName: mood.symbol)
                    .font(.system(size: 120, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
                    .offset(y: -40)
            }
        }
    }

    private func collageSlots(_ count: Int) -> [(x: CGFloat, y: CGFloat, d: CGFloat)] {
        switch count {
        case 0: return []
        case 1: return [(0.5, 0.34, 0.66)]
        case 2: return [(0.40, 0.28, 0.60), (0.72, 0.52, 0.36)]
        default: return [(0.37, 0.257, 0.594), (0.76, 0.48, 0.333), (0.457, 0.608, 0.29)]
        }
    }

    // MARK: Caption

    private var text: (eyebrow: String, title: String, subtitle: String, eyebrowColour: Color) {
        let artist = pick.artistName ?? ""
        let photo = Color.white.opacity(0.62)
        switch pick.kind {
        case .latestRelease:
            return (String(localized: "New from \(artist)"), pick.title, pick.subtitle, photo)
        case .personalStation:
            let first = auth.account?.name.split(separator: " ").first.map(String.init)
                ?? AppSettings.shared.displayName.split(separator: " ").first.map(String.init)
            return (String(localized: "Made for You"),
                    first.map { String(localized: "\($0)’s Station") } ?? String(localized: "Your Station"), "", Color(hex: 0xFFD2DA))
        case .mood:
            let mood = pick.mood ?? .feelGood
            return (String(localized: "Mood for You"), mood.title, mood.line, mood.colours.eyebrow)
        case .artistAndSimilar:
            return (String(localized: "Featuring \(artist)"), String(localized: "\(artist) & Similar Artists"), "",
                    CollagePalette.for(artist).eyebrow)
        case .featuredArtist:
            return (String(localized: "Featuring \(artist)"), pick.title, pick.subtitle, photo)
        case .newReleaseMix:
            return (String(localized: "Made for You"), pick.title, pick.subtitle, photo)
        case .discoveryStation:
            return (String(localized: "Made for You"), String(localized: "Discovery Station"), "", Color(hex: 0xCDBDFF))
        }
    }

    private var caption: some View {
        let text = self.text
        return VStack(alignment: .leading, spacing: 0) {
            Text(text.eyebrow).font(.inter(13)).foregroundStyle(text.eyebrowColour).lineLimit(1)
            Text(text.title).font(.inter(17, .semibold)).foregroundStyle(.white).lineLimit(2)
            if !text.subtitle.isEmpty {
                Text(text.subtitle).font(.inter(13)).foregroundStyle(.white.opacity(0.86)).lineLimit(2)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .bottom], 16)
    }

    // MARK: Tap

    private func open() {
        switch pick.kind {
        case .latestRelease:
            if let browse = pick.browse { navigation.open(.browse(browse)) }
        case .mood:
            guard let mood = pick.mood else { return }
            Task { await playMood(mood) }
        default:
            if let watch = pick.watch { player.playWatchTarget(watch, source: text.title) }
        }
    }

    /// Two of the mood's own playlists, shuffled together (Android `moodQueue`).
    private func playMood(_ mood: TopPickMood) async {
        guard let shelves = try? await MusicRepository.shelves(browseId: "FEmusic_moods_and_genres_category", params: mood.params)
        else { return }
        let playlists = shelves.flatMap(\.items).compactMap(\.asBrowse).filter { $0.type == .playlist }.shuffled().prefix(2)
        var songs: [Song] = []
        for playlist in playlists {
            if let page = try? await MusicRepository.playlist(playlist.browseId) { songs += page.songs }
        }
        guard !songs.isEmpty else { return }
        player.play(songs.shuffled(), source: mood.title)
    }
}

/// A release's card: the cover whole at the top, its lower edge running on
/// out of focus behind the caption.
private struct ReleaseArt: View {
    var url: String?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black
                ArtworkView(url: Artwork.url(url, size: 120), cornerRadius: 0)
                    .frame(width: geo.size.width, height: geo.size.height * 0.42)
                    .blur(radius: 24)
                    .scaleEffect(1.3)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .clipped()
                LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.45), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                ArtworkView(url: Artwork.url(url, size: 720), cornerRadius: 0)
                    .frame(width: geo.size.width, height: geo.size.width)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            }
        }
    }
}

/// Folded-paper chevrons for the two "Made for You" stations.
private struct Chevrons: View {
    var colours: [Color]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for index in 0..<6 {
                    let phase = sin(t * 0.6 + Double(index) * 0.8)
                    let y = size.height * (0.12 + Double(index) * 0.1) + phase * 6
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width / 2, y: y + size.width * 0.28))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y + 26))
                    path.addLine(to: CGPoint(x: size.width / 2, y: y + size.width * 0.28 + 26))
                    path.addLine(to: CGPoint(x: 0, y: y + 26))
                    path.closeSubpath()
                    canvas.fill(path, with: .color(colours[index % colours.count].opacity(0.55)))
                }
            }
        }
    }
}

/// Vivid backdrops for the artist collages, one per artist (Android `CollagePalettes`).
struct CollagePalette {
    var top: Color
    var bottom: Color
    var eyebrow: Color

    static let all = [
        CollagePalette(top: Color(hex: 0x8F3F00), bottom: Color(hex: 0xFF6A0F), eyebrow: Color(hex: 0xFFC48A)),
        CollagePalette(top: Color(hex: 0x2D8A20), bottom: Color(hex: 0x4FD22C), eyebrow: Color(hex: 0xCBFFA3)),
        CollagePalette(top: Color(hex: 0x173E9E), bottom: Color(hex: 0x2F7BFF), eyebrow: Color(hex: 0xC0D8FF)),
        CollagePalette(top: Color(hex: 0x4A1E99), bottom: Color(hex: 0x8A4BFF), eyebrow: Color(hex: 0xDCC8FF)),
        CollagePalette(top: Color(hex: 0x0B6E6E), bottom: Color(hex: 0x14B8A6), eyebrow: Color(hex: 0xB5FFF3)),
        CollagePalette(top: Color(hex: 0x8E1426), bottom: Color(hex: 0xF0364F), eyebrow: Color(hex: 0xFFC4CC)),
    ]

    /// The same palette for the same name every launch (a stable hash, unlike `hashValue`).
    static func `for`(_ name: String) -> CollagePalette {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return all[Int(hash % UInt32(all.count))]
    }
}
