import Foundation
import SwiftUI

// Home's "Top Picks for You" (Android `TopPicks.kt`): a row of tall cards,
// each a release, an artist or a station picked from the listener's history.
// Queues are fetched only when a card is tapped.

struct TopPick: Identifiable, Hashable {
    enum Kind: Hashable { case latestRelease, personalStation, mood, artistAndSimilar, featuredArtist, newReleaseMix, discoveryStation }

    var kind: Kind
    var title = ""
    var subtitle = ""
    var artistName: String?
    var images: [String] = []
    var browse: BrowseItem?
    var watch: WatchTarget?
    var mood: TopPickMood?

    var id: String { "\(kind)|\(title)|\(artistName ?? "")|\(mood?.rawValue ?? "")" }
}

/// Apple Music's seven Find Your Mood moods, each played from one of YouTube
/// Music's mood categories (the ids are the same in every language).
enum TopPickMood: String, CaseIterable, Hashable {
    case energy, relax, feelingBlue, feelGood, focus, heartbreak, love

    var params: String {
        switch self {
        case .energy: return "ggMPOg1uX2lRZUZiMnNrQnJW"
        case .relax: return "ggMPOg1uX1JOQWZFeDByc2Jm"
        case .feelingBlue, .heartbreak: return "ggMPOg1uX0JLQ0gySWZKZVY1"
        case .feelGood: return "ggMPOg1uXzZQbDB5eThLRTQ3"
        case .focus: return "ggMPOg1uX0NvNGNhWThMYWRh"
        case .love: return "ggMPOg1uX0FzQ2FhZWtUY211"
        }
    }

    var title: String {
        switch self {
        case .energy: return String(localized: "Energy")
        case .relax: return String(localized: "Relax")
        case .feelingBlue: return String(localized: "Feeling Blue")
        case .feelGood: return String(localized: "Feel Good")
        case .focus: return String(localized: "Focus")
        case .heartbreak: return String(localized: "Heartbreak")
        case .love: return String(localized: "Love")
        }
    }

    var line: String {
        switch self {
        case .energy: return String(localized: "High-voltage tracks to keep you moving.")
        case .relax: return String(localized: "Easy, soothing sounds to slow things down.")
        case .feelingBlue: return String(localized: "Sad songs for when you need them.")
        case .feelGood: return String(localized: "Bright, upbeat songs to lift the day.")
        case .focus: return String(localized: "Steady music to keep you in the zone.")
        case .heartbreak: return String(localized: "Breakup anthems, one tear at a time.")
        case .love: return String(localized: "Romantic songs for the moment.")
        }
    }

    /// Card colours: deep, light, and the eyebrow line (Android `MoodStyle`).
    var colours: (deep: Color, light: Color, eyebrow: Color) {
        switch self {
        case .energy: return (Color(hex: 0x1EBD38), Color(hex: 0xE2F6A2), Color(hex: 0xE8FF9C))
        case .relax: return (Color(hex: 0x31AFF3), Color(hex: 0xB4E9FF), Color(hex: 0xD6F3FF))
        case .feelingBlue: return (Color(hex: 0x253AB2), Color(hex: 0x6CC4FF), Color(hex: 0xA9DBFF))
        case .feelGood: return (Color(hex: 0xF2A900), Color(hex: 0xFFE8A0), Color(hex: 0xFFF27A))
        case .focus: return (Color(hex: 0xF28400), Color(hex: 0xFFD6A4), Color(hex: 0xFFE2B8))
        case .heartbreak: return (Color(hex: 0xEA3520), Color(hex: 0xFFA690), Color(hex: 0xFFC9BC))
        case .love: return (Color(hex: 0xF34CA0), Color(hex: 0xFFB8DC), Color(hex: 0xFFD0EA))
        }
    }

    var symbol: String {
        switch self {
        case .energy: return "bolt.fill"
        case .relax: return "cloud.fill"
        case .feelingBlue: return "moon.fill"
        case .feelGood: return "sun.max.fill"
        case .focus: return "scope"
        case .heartbreak: return "heart.slash.fill"
        case .love: return "heart.fill"
        }
    }

    /// Leaning on the hour, as Android does: usually a mood that suits it.
    static func forNow(_ date: Date = Date()) -> TopPickMood {
        let hour = Calendar.current.component(.hour, from: date)
        let suited: [TopPickMood]
        switch hour {
        case 5...8: suited = [.energy, .feelGood, .focus]
        case 9...11: suited = [.focus, .feelGood, .energy]
        case 12...16: suited = [.feelGood, .focus, .energy, .relax]
        case 17...19: suited = [.energy, .feelGood, .relax]
        case 20...22: suited = [.love, .relax, .heartbreak, .feelGood]
        default: suited = [.relax, .feelingBlue, .heartbreak, .love]
        }
        return Double.random(in: 0..<1) < 0.7 ? suited.randomElement()! : allCases.randomElement()!
    }
}

@MainActor
@Observable
final class TopPicksStore {
    static let shared = TopPicksStore()
    private(set) var picks: [TopPick] = []
    private var builtFor: Set<String> = []

    /// Builds the row once per launch (or again when [force]d by pull-to-refresh).
    func build(homeShelves: [HomeShelf], force: Bool = false) async {
        guard force || picks.isEmpty else { return }
        let history = LibraryStore.shared.history.map(\.song)
        guard !history.isEmpty else { picks = []; return }

        let ranked = Self.weightedSample(Self.rankArtists(history).prefix(10).map { $0 }, count: 3)
        var pages: [(id: String, name: String, page: ArtistPage)] = []
        await withTaskGroup(of: (Int, String, String, ArtistPage?).self) { group in
            for (index, artist) in ranked.enumerated() {
                group.addTask { (index, artist.id, artist.name, try? await MusicRepository.artist(artist.id)) }
            }
            var found: [(Int, String, String, ArtistPage)] = []
            for await (index, id, name, page) in group {
                if let page { found.append((index, id, name, page)) }
            }
            pages = found.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2, $0.3) }
        }

        let mixes = Self.findMixes(homeShelves)
        var rest: [TopPick] = []
        if let watch = mixes[.supermix] ?? history.first.map({ WatchTarget(videoId: $0.videoId, playlistId: "RDAMVM\($0.videoId)") }) {
            rest.append(TopPick(kind: .personalStation, watch: watch))
        }
        rest.append(TopPick(kind: .mood, mood: .forNow()))
        if let first = pages.first, let pick = Self.andSimilar(first) { rest.append(pick) }
        if pages.count > 1, let pick = Self.featured(pages[1]) { rest.append(pick) }
        if let mix = mixes[.newRelease], let item = mixes.items[.newRelease] {
            rest.append(TopPick(kind: .newReleaseMix, title: item.title, subtitle: item.subtitle,
                                images: [item.thumbnailUrl].compactMap { $0 }, watch: mix))
        }
        if pages.count > 2, let pick = Self.andSimilar(pages[2]) { rest.append(pick) }
        if let discover = mixes[.discover] {
            rest.append(TopPick(kind: .discoveryStation, watch: discover))
        } else if let seed = pages.first, let radio = seed.page.radio {
            rest.append(TopPick(kind: .discoveryStation, artistName: seed.name, watch: radio))
        }
        picks = [Self.latestRelease(pages)].compactMap { $0 } + rest.shuffled()
    }

    // MARK: Artists

    private struct ArtistRef { var id: String; var name: String; var score: Double }

    /// Each history row counts once, a little more the more recent it is.
    private static func rankArtists(_ history: [Song]) -> [ArtistRef] {
        var scores: [String: ArtistRef] = [:]
        for (index, song) in history.prefix(500).enumerated() {
            guard let id = song.artistId, id.hasPrefix("UC"), !song.artist.isEmpty,
                  song.artist.caseInsensitiveCompare("Various Artists") != .orderedSame else { continue }
            let recency = 1 - Double(index) / Double(max(history.count, 1))
            let name = LyricsQuery.primaryArtist(song.artist)
            scores[id, default: ArtistRef(id: id, name: name, score: 0)].score += 1 + recency * 0.5
        }
        return scores.values.sorted { $0.score > $1.score }
    }

    /// [count] at random, the higher an artist sits the likelier.
    private static func weightedSample(_ ranked: [ArtistRef], count: Int) -> [ArtistRef] {
        var pool = ranked.enumerated().map { (ref: $0.element, weight: 1.0 / Double($0.offset + 1)) }
        var chosen: [ArtistRef] = []
        while chosen.count < count, !pool.isEmpty {
            let total = pool.reduce(0) { $0 + $1.weight }
            var roll = Double.random(in: 0..<total)
            let index = pool.firstIndex { roll -= $0.weight; return roll < 0 } ?? pool.count - 1
            chosen.append(pool.remove(at: index).ref)
        }
        return chosen
    }

    private static func latestRelease(_ pages: [(id: String, name: String, page: ArtistPage)]) -> TopPick? {
        struct Candidate { var rank: Int; var name: String; var item: ShelfItem; var year: Int; var single: Bool }
        let candidates = pages.enumerated().flatMap { rank, artist in
            artist.page.shelves.compactMap { shelf -> Candidate? in
                guard let item = shelf.items.first, item.browseId?.hasPrefix("MPRE") == true else { return nil }
                let year = item.subtitle.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression)
                    .flatMap { Int(item.subtitle[$0]) } ?? 0
                return Candidate(rank: rank, name: artist.page.name.isEmpty ? artist.name : artist.page.name, item: item,
                                 year: year, single: item.subtitle.localizedCaseInsensitiveContains("Single"))
            }
        }
        guard let best = candidates.max(by: { a, b in
            if a.year != b.year { return a.year < b.year }
            if a.single != b.single { return !a.single }
            return a.rank > b.rank
        }), let browse = best.item.asBrowse else { return nil }
        return TopPick(kind: .latestRelease, title: best.item.title, subtitle: best.item.subtitle,
                       artistName: best.name, images: [best.item.thumbnailUrl].compactMap { $0 }, browse: browse)
    }

    private static func related(_ page: ArtistPage) -> [ShelfItem] {
        page.shelves.flatMap(\.items).filter { $0.browseId?.hasPrefix("UC") == true }
    }

    private static func andSimilar(_ artist: (id: String, name: String, page: ArtistPage)) -> TopPick? {
        guard let radio = artist.page.radio, let face = artist.page.thumbnailUrl else { return nil }
        let others = related(artist.page).compactMap(\.thumbnailUrl).prefix(2)
        let name = artist.page.name.isEmpty ? artist.name : artist.page.name
        return TopPick(kind: .artistAndSimilar, title: name, artistName: name, images: [face] + others,
                       browse: BrowseItem(browseId: artist.id, title: name, subtitle: "", type: .artist), watch: radio)
    }

    private static func featured(_ artist: (id: String, name: String, page: ArtistPage)) -> TopPick? {
        guard let watch = artist.page.shuffle ?? artist.page.radio, let face = artist.page.thumbnailUrl else { return nil }
        let name = artist.page.name.isEmpty ? artist.name : artist.page.name
        return TopPick(kind: .featuredArtist, title: name, subtitle: artist.page.subscribers ?? "", artistName: name,
                       images: [face], browse: BrowseItem(browseId: artist.id, title: name, subtitle: "", type: .artist),
                       watch: watch)
    }

    // MARK: Mixes

    private enum MixKind { case supermix, discover, newRelease }

    private struct Mixes {
        var targets: [MixKind: WatchTarget] = [:]
        var items: [MixKind: ShelfItem] = [:]
        subscript(_ kind: MixKind) -> WatchTarget? { targets[kind] }
    }

    /// The account's mixes on Home: all `RDTMAK…` playlists, told apart by title.
    private static func findMixes(_ shelves: [HomeShelf]) -> Mixes {
        var found = Mixes()
        let mixes = shelves.flatMap(\.items).filter { item in
            item.browseId.map { $0.replacingOccurrences(of: "VL", with: "", options: .anchored).hasPrefix("RDTMAK") } == true
        }
        for item in mixes {
            let title = item.title.lowercased()
            let kind: MixKind? = title.contains("supermix") ? .supermix
                : title.contains("discover") ? .discover
                : title.contains("new release") ? .newRelease : nil
            guard let kind, found.targets[kind] == nil, let id = item.browseId else { continue }
            found.targets[kind] = WatchTarget(videoId: nil,
                                              playlistId: id.replacingOccurrences(of: "VL", with: "", options: .anchored))
            found.items[kind] = item
        }
        if found.targets.isEmpty, let first = mixes.first, let id = first.browseId {
            found.targets[.supermix] = WatchTarget(videoId: nil,
                                                   playlistId: id.replacingOccurrences(of: "VL", with: "", options: .anchored))
        }
        return found
    }
}

extension Artwork {
    /// Google artwork cut to [width]×[height] by the image server (it crops a
    /// wide artist banner around the subject); other URLs sized as usual.
    static func cropped(_ raw: String?, width: Int, height: Int) -> URL? {
        guard let raw else { return nil }
        if let range = raw.range(of: #"=w\d+-h\d+[^/?]*$"#, options: .regularExpression) {
            return URL(string: raw.replacingCharacters(in: range, with: "=w\(width)-h\(height)-p-l90-rj"))
        }
        return url(raw, size: max(width, height))
    }
}
