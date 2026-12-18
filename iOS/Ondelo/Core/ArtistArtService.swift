import Foundation

/// What Apple Music shows at the top of an artist's page: a photograph, for some a looping
/// video in its place, and for some their name as a drawn logo. The wide versions suit the Mac.
struct ArtistArt: Sendable {
    var photo: URL?
    var widePhoto: URL?
    var video: URL?
    var wideVideo: URL?
    var logo: URL?
    /// Width over height.
    var logoAspect: CGFloat = 1
}

/// Finds an artist's `ArtistArt` (Android's `AppleArtistArtRepository`). The iTunes search turns
/// the name into Apple artists, and the artist's public page carries the art in the data it embeds.
/// That data isn't a published API, so anything unexpected just means no art.
///
/// A name is not an identity: an Apple artist only counts when they share a song or release
/// title with the YouTube page.
actor ArtistArtService {
    static let shared = ArtistArtService()

    /// Settled answers by YouTube browse id, "none" included. Failed requests aren't kept.
    private var cache: [String: ArtistArt?] = [:]

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 12
        return URLSession(configuration: configuration)
    }()

    func art(browseId: String, page: ArtistPage) async -> ArtistArt? {
        if let known = cache[browseId] { return known }
        let name = Self.matchKey(page.name)
        let releases = page.shelves.flatMap(\.items).filter { $0.browseId?.hasPrefix("MPRE") == true }.map(\.title)
        let titles = Set((page.songs.map(\.title) + releases).compactMap(Self.titleKey))
        guard !name.isEmpty, !titles.isEmpty else { return nil }
        do {
            let found = try await lookup(page.name, key: name, titles: titles)
            cache.updateValue(found, forKey: browseId)
            return found
        } catch {
            return nil
        }
    }

    private func lookup(_ name: String, key: String, titles: Set<String>) async throws -> ArtistArt? {
        var search = URLComponents(string: "https://itunes.apple.com/search")!
        search.queryItems = [.init(name: "term", value: name), .init(name: "entity", value: "musicArtist"), .init(name: "limit", value: "5")]
        for artist in try await results(search.url!) {
            guard let found = artist["artistName"] as? String, Self.matchKey(found) == key, let id = artist["artistId"] as? Int else { continue }
            // Every artist of that name is checked: the first one is often the wrong one of two.
            let songs = try await results(URL(string: "https://itunes.apple.com/lookup?id=\(id)&entity=song&limit=200")!)
            let shares = songs.contains { song in
                ["trackName", "collectionName"].contains { (song[$0] as? String).flatMap(Self.titleKey).map(titles.contains) == true }
            }
            guard shares else { continue }
            let link = (artist["artistLinkUrl"] as? String)?.split(separator: "?").first.map(String.init)
            guard let url = URL(string: link ?? "https://music.apple.com/us/artist/\(id)") else { return nil }
            return Self.parse(String(decoding: try await get(url), as: UTF8.self))
        }
        return nil
    }

    private func results(_ url: URL) async throws -> [[String: Any]] {
        let root = try JSONSerialization.jsonObject(with: try await get(url)) as? [String: Any]
        return root?["results"] as? [[String: Any]] ?? []
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Reading the page

    private static func parse(_ html: String) -> ArtistArt? {
        guard let marker = html.range(of: "id=\"serialized-server-data\""),
              let start = html.range(of: ">", range: marker.upperBound..<html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let data = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)),
              let header = header(in: data) else { return nil }
        func dictionary(_ key: String) -> [String: Any]? { (header[key] as? [String: Any])?["dictionary"] as? [String: Any] }
        func video(_ key: String, _ kinds: [String]) -> (URL, [String: Any]?)? {
            for kind in kinds {
                if let clip = dictionary(key)?[kind] as? [String: Any], let raw = clip["video"] as? String, raw.hasPrefix("https"), let url = URL(string: raw) {
                    return (url, clip["previewFrame"] as? [String: Any])
                }
            }
            return nil
        }
        let square = video("videoArtwork", ["motionArtistSquare1x1"])
        let wide = video("wideVideoArtwork", ["motionArtistWide16x9", "motionArtistFullscreen16x9"])
        let logo = image(dictionary("artistLogo"), width: 1000, format: "png")
        return ArtistArt(photo: image(dictionary("artwork") ?? dictionary("colorBackdropArtwork"), width: 1200)?.url,
                         // The video's own first frame, so it starts without a change of picture.
                         widePhoto: (image(wide?.1, width: 2000) ?? image(dictionary("wideArtwork"), width: 2000))?.url,
                         video: square?.0, wideVideo: wide?.0,
                         logo: logo?.url, logoAspect: logo?.aspect ?? 1)
    }

    /// The first object anywhere in `node` with an `artistLogo` key (null for most artists).
    private static func header(in node: Any) -> [String: Any]? {
        if let object = node as? [String: Any] {
            if object["artistLogo"] != nil { return object }
            for value in object.values { if let found = header(in: value) { return found } }
        } else if let list = node as? [Any] {
            for value in list { if let found = header(in: value) { return found } }
        }
        return nil
    }

    private static func image(_ art: [String: Any]?, width: Int, format: String = "jpg") -> (url: URL, aspect: CGFloat)? {
        guard let art, let template = art["url"] as? String, template.contains("{w}"),
              let w = art["width"] as? Int, let h = art["height"] as? Int, w > 0, h > 0 else { return nil }
        let filled = template.replacingOccurrences(of: "{w}", with: "\(width)").replacingOccurrences(of: "{h}", with: "\(width * h / w)")
            .replacingOccurrences(of: "{c}", with: "bb").replacingOccurrences(of: "{f}", with: format)
        return URL(string: filled).map { ($0, CGFloat(w) / CGFloat(h)) }
    }

    // MARK: Matching (Android's `AppleCatalogue`)

    /// Case, accents and punctuation don't make two names different, and a `$` is an S.
    static func matchKey(_ name: String) -> String {
        let plain = name.lowercased().replacingOccurrences(of: "$", with: "s").decomposedStringWithCanonicalMapping
        return String(String.UnicodeScalarView(plain.unicodeScalars.filter { CharacterSet.letters.subtracting(.nonBaseCharacters).union(.decimalDigits).contains($0) }))
    }

    /// Without Apple's " - Single" and bracketed features. Short titles ("Intro") prove nothing.
    static func titleKey(_ title: String) -> String? {
        var base = title
        for cut in [" (", " ["] { if let range = base.range(of: cut) { base = String(base[..<range.lowerBound]) } }
        for suffix in [" - Single", " - EP"] where base.hasSuffix(suffix) { base.removeLast(suffix.count) }
        let key = matchKey(base)
        return key.count >= 4 ? key : nil
    }
}
