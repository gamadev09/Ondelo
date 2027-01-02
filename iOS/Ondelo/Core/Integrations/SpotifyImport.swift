import Foundation
import Observation

/// Copies a public Spotify playlist or album into a playlist on this
/// iPhone, matching each track on YouTube Music (title, artist, length).
/// Reads Spotify's public embed page, so no Spotify account is needed; the
/// embed lists up to 50 tracks. Port of the Android Spotify import.
@MainActor
@Observable
final class SpotifyImport {
    static let shared = SpotifyImport()

    enum Phase: Equatable {
        case idle
        case reading
        case matching(done: Int, total: Int)
        case finished(name: String, matched: Int, total: Int)
        case failed(String)
    }

    enum Privacy: String, CaseIterable, Identifiable {
        case privateList = "PRIVATE"
        case unlisted = "UNLISTED"
        case publicList = "PUBLIC"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .privateList: "Private"
            case .unlisted: "Unlisted"
            case .publicList: "Public"
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var unmatched: [String] = []
    private(set) var savedToYouTube = false

    func reset() {
        phase = .idle
        unmatched = []
        savedToYouTube = false
    }

    /// `open.spotify.com/playlist/<id>`, `/album/<id>`, `spotify:playlist:<id>`, with or without `intl-xx/`.
    static func parse(_ link: String) -> (kind: String, id: String)? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"(playlist|album)[/:]([A-Za-z0-9]{22})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let kind = Range(match.range(at: 1), in: text), let id = Range(match.range(at: 2), in: text) else { return nil }
        return (String(text[kind]), String(text[id]))
    }

    /// Resolves `spotify.link` / `spoti.fi` short links via redirect if needed.
    private static func resolveLink(_ raw: String) async -> (kind: String, id: String)? {
        if let parsed = parse(raw) { return parsed }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("spotify.link") || trimmed.contains("spoti.fi"),
              let url = URL(string: trimmed) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let finalURL = response.url?.absoluteString else { return nil }
        return parse(finalURL)
    }

    func run(_ link: String, saveToYouTube: Bool = false, privacy: Privacy = .privateList) async {
        phase = .reading
        unmatched = []
        savedToYouTube = false
        guard let (kind, id) = await Self.resolveLink(link) else {
            phase = .failed("That isn't a Spotify playlist or album link.")
            return
        }
        guard let entity = await Self.embed(kind: kind, id: id) else {
            phase = .failed("Spotify didn't share that one. Is it public?")
            return
        }
        let name = entity["name"].string ?? entity["title"].string ?? "Spotify import"
        let tracks = entity["trackList"].array
        guard !tracks.isEmpty else {
            phase = .failed("That playlist is empty.")
            return
        }
        var songs: [Song] = []
        for (index, track) in tracks.enumerated() {
            phase = .matching(done: index + 1, total: tracks.count)
            let title = track["title"].string ?? ""
            let artists = (track["subtitle"].string ?? "").replacingOccurrences(of: "\u{00A0}", with: " ")
            let seconds = (track["duration"].double ?? 0) / 1000
            if let song = await Self.match(title: title, artist: artists, seconds: seconds) {
                songs.append(song)
            } else {
                unmatched.append("\(title) — \(artists)")
            }
        }
        guard !songs.isEmpty else {
            phase = .failed("No matching tracks were found on YouTube Music.")
            return
        }
        if saveToYouTube && AuthStore.shared.isSignedIn {
            do {
                _ = try await InnerTube.shared.createPlaylist(
                    title: name,
                    description: "Imported from Spotify",
                    privacy: privacy.rawValue,
                    videoIds: songs.map(\.videoId)
                )
                savedToYouTube = true
            } catch {
                _ = LibraryStore.shared.createPlaylist(name, songs: songs)
                savedToYouTube = false
            }
        } else {
            _ = LibraryStore.shared.createPlaylist(name, songs: songs)
            savedToYouTube = false
        }
        phase = .finished(name: name, matched: songs.count, total: tracks.count)
    }

    private static func embed(kind: String, id: String) async -> JSON? {
        guard let url = URL(string: "https://open.spotify.com/embed/\(kind)/\(id)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8),
              let start = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let json = try? JSON(data: Data(html[start.upperBound..<end.lowerBound].utf8)) else { return nil }
        let entity = json["props"]["pageProps"]["state"]["data"]["entity"]
        return entity.exists ? entity : nil
    }

    /// The best YouTube Music song for a Spotify track: same title core,
    /// an overlapping artist, and within 5 s when both lengths are known.
    static func match(title: String, artist: String, seconds: Double) async -> Song? {
        let primary = LyricsQuery.primaryArtist(artist)
        guard let page = try? await MusicRepository.search("\(LyricsQuery.title(title)) \(primary)", filter: .songs) else { return nil }
        let wanted = LyricsQuery.normalized(LyricsQuery.title(title))
        let candidates = page.results.compactMap { result -> Song? in
            if case .song(let song) = result { return song }
            return nil
        }
        func score(_ song: Song) -> Int {
            var score = 0
            let name = LyricsQuery.normalized(LyricsQuery.title(song.title))
            if name == wanted { score += 4 } else if name.contains(wanted) || wanted.contains(name) { score += 2 }
            if LyricsQuery.normalized(song.artist).contains(LyricsQuery.normalized(primary)) { score += 3 }
            if seconds > 0, let d = song.durationSeconds {
                if abs(d - seconds) <= 3 { score += 3 } else if abs(d - seconds) > 15 { score -= 3 }
            }
            return score
        }
        return candidates.prefix(6).max { score($0) < score($1) }.flatMap { score($0) >= 4 ? $0 : nil }
    }
}
