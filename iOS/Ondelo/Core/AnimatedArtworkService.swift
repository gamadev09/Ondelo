import Foundation

/// Fetches Apple Music's public `editorialVideo` HLS animated album artwork
/// using the web player's catalog token — zero third-party dependencies.
actor AnimatedArtworkService {
    static let shared = AnimatedArtworkService()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg)
    }()

    private var cachedToken: String?
    private var tokenExpiry: Date = .distantPast
    private var retryTokenAfter: Date = .distantPast

    /// Keyed by normalized `artist|album|title`. Stores `.some(URL)` or `.some(nil)` for negative cache.
    private var urlCache: [String: URL?] = [:]
    /// Lookups in flight, so two views asking for the same art share one.
    private var inFlight: [String: Task<URL?, Never>] = [:]
    /// Whether a request failed (network, 401, 5xx) during one lookup: a miss then isn't trusted
    /// enough to remember. One per lookup, carried as a task local: it used to be a single
    /// property, and an actor lets a second lookup start while the first waits on the network,
    /// so the second one's reset wiped the first one's failure and a dropped request got
    /// remembered as "this album has no motion art" until the app restarted.
    private final class FailureFlag: @unchecked Sendable { var failed = false }
    @TaskLocal private static var lookupFailure: FailureFlag?
    private func noteFailure() { Self.lookupFailure?.failed = true }
    private var tokenTask: Task<String?, Never>?
    /// Verified albumId -> HLS URL cache so tracks from the same album resolve instantly.
    private var albumCache: [String: URL?] = [:]

    private let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var storefront: String {
        if let code = Locale.current.region?.identifier, code.count == 2 {
            return code.lowercased()
        }
        return "us"
    }

    func videoURL(title: String, artist: String, album: String? = nil) async -> URL? {
        let cleanTitle = stripNoise(title)
        let cleanArtist = primaryArtist(artist)
        let cleanAlbum = album.map(stripNoise).flatMap { $0.isEmpty ? nil : $0 }

        let key = "\(normalize(cleanArtist))|\(normalize(cleanAlbum ?? ""))|\(normalize(cleanTitle))"
        if let cached = urlCache[key] {
            return cached
        }
        if let running = inFlight[key] { return await running.value }
        let task = Task {
            let flag = FailureFlag()
            return await Self.$lookupFailure.withValue(flag) {
                await self.lookup(key: key, title: cleanTitle, artist: cleanArtist, album: cleanAlbum, failure: flag)
            }
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    private func lookup(key: String, title cleanTitle: String, artist cleanArtist: String, album cleanAlbum: String?, failure: FailureFlag) async -> URL? {
        guard let token = await webPlayerToken() else { return nil }

        let storefronts = Array(NSOrderedSet(array: [storefront, "us"]).compactMap { $0 as? String })

        for sf in storefronts {
            // Stage 1: If we know the album name, search albums directly for highest accuracy.
            if let cleanAlbum {
                let term = "\(cleanArtist) \(cleanAlbum)"
                if let found = await searchAlbums(term: term, artist: cleanArtist, album: cleanAlbum, storefront: sf, token: token) {
                    urlCache[key] = found
                    return found
                }
            }

            // Stage 2: Search songs by artist + title, verify artist & title match, then resolve its album editorialVideo.
            let songTerm = "\(cleanArtist) \(cleanTitle)"
            if let found = await searchSongs(term: songTerm, artist: cleanArtist, title: cleanTitle, album: cleanAlbum, storefront: sf, token: token) {
                urlCache[key] = found
                return found
            }
        }

        // `dict[key] = nil` would delete the entry; store "no video" explicitly,
        // but only when every request actually got an answer.
        if !failure.failed { urlCache.updateValue(nil, forKey: key) }
        return nil
    }

    // MARK: - Stage 1: Album Search

    private func searchAlbums(
        term: String,
        artist: String,
        album: String,
        storefront: String,
        token: String
    ) async -> URL? {
        guard let results = await performSearch(term: term, types: "albums", limit: 12, storefront: storefront, token: token),
              let albums = (results["albums"] as? [String: Any])?["data"] as? [[String: Any]] else {
            return nil
        }


        var bestCandidate: (score: Int, id: String, attrs: [String: Any])?
        for item in albums {
            guard let id = item["id"] as? String,
                  let attrs = item["attributes"] as? [String: Any],
                  let artistName = attrs["artistName"] as? String,
                  let albumName = attrs["name"] as? String else { continue }

            let aScore = matchScore(candidate: artistName, target: artist)
            let nScore = matchScore(candidate: albumName, target: album)
            guard aScore >= 60 && nScore >= 60 else { continue }

            let hasVideoBonus = extractEditorialVideo(from: attrs) != nil ? 15 : 0
            let total = aScore + nScore + hasVideoBonus
            if bestCandidate == nil || total > bestCandidate!.score {
                bestCandidate = (total, id, attrs)
            }
        }

        guard let best = bestCandidate else { return nil }
        if let direct = extractEditorialVideo(from: best.attrs) {
            albumCache["\(storefront):\(best.id)"] = direct
            return direct
        }
        return await fetchAlbumEditorialVideo(albumId: best.id, storefront: storefront, token: token)
    }

    // MARK: - Stage 2: Song Search -> Album Editorial Video

    private func searchSongs(
        term: String,
        artist: String,
        title: String,
        album: String?,
        storefront: String,
        token: String
    ) async -> URL? {
        guard let results = await performSearch(term: term, types: "songs", limit: 12, storefront: storefront, token: token),
              let songs = (results["songs"] as? [String: Any])?["data"] as? [[String: Any]] else {
            return nil
        }

        var ranked: [(score: Int, albumId: String?, attrs: [String: Any])] = []
        for item in songs {
            guard let attrs = item["attributes"] as? [String: Any],
                  let artistName = attrs["artistName"] as? String,
                  let songName = attrs["name"] as? String else { continue }

            let aScore = matchScore(candidate: artistName, target: artist)
            let tScore = matchScore(candidate: songName, target: title)
            guard aScore >= 60 && tScore >= 60 else { continue }

            var albumBonus = 0
            if let album, let songAlbum = attrs["albumName"] as? String {
                albumBonus = matchScore(candidate: songAlbum, target: album) / 2
            }
            let albumId = (attrs["url"] as? String).flatMap(extractAlbumId)
            ranked.append((aScore + tScore + albumBonus, albumId, attrs))
        }

        ranked.sort { $0.score > $1.score }

        for candidate in ranked.prefix(3) {
            if let direct = extractEditorialVideo(from: candidate.attrs) {
                return direct
            }
            if let albumId = candidate.albumId,
               let hls = await fetchAlbumEditorialVideo(albumId: albumId, storefront: storefront, token: token) {
                return hls
            }
        }

        return nil
    }

    // MARK: - Network Helpers

    private func performSearch(
        term: String,
        types: String,
        limit: Int,
        storefront: String,
        token: String
    ) async -> [String: Any]? {
        var comps = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "types", value: types),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "extend", value: "editorialVideo")
        ]
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else { noteFailure(); return nil }

        if http.statusCode == 401 {
            cachedToken = nil
            tokenExpiry = .distantPast
            noteFailure()
            return nil
        }
        guard http.statusCode == 200 || { noteFailure(); return false }(),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any] else { return nil }

        return results
    }

    private func fetchAlbumEditorialVideo(albumId: String, storefront: String, token: String) async -> URL? {
        let cacheKey = "\(storefront):\(albumId)"
        if let cached = albumCache[cacheKey] {
            return cached
        }
        guard let url = URL(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/albums/\(albumId)?extend=editorialVideo") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            noteFailure()
            return nil
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]],
              let attrs = items.first?["attributes"] as? [String: Any] else {
            albumCache.updateValue(nil, forKey: cacheKey)
            return nil
        }

        let found = extractEditorialVideo(from: attrs)
        albumCache.updateValue(found, forKey: cacheKey)
        return found
    }

    private func extractEditorialVideo(from attributes: [String: Any]) -> URL? {
        guard let ev = attributes["editorialVideo"] as? [String: Any] else { return nil }
        func first(_ keys: [String]) -> URL? {
            for key in keys {
                if let entry = ev[key] as? [String: Any], let raw = entry["video"] as? String, let url = URL(string: raw) {
                    return url
                }
            }
            return nil
        }
        let square = first(["motionDetailSquare", "motionSquareVideo1x1"])
        let tall = first(["motionDetailTall", "motionTallVideo3x4"])
        guard let main = square ?? tall else { return nil }
        if let tall { tallVideos[main] = tall }
        return main
    }

    /// The 3:4 version of a video `videoURL` returned, when the album has one.
    private var tallVideos: [URL: URL] = [:]
    func tallVideo(for square: URL) -> URL? { tallVideos[square] }

    private func extractAlbumId(from urlString: String) -> String? {
        guard let range = urlString.range(of: #"/album/[^/]+/(\d+)"#, options: .regularExpression) else { return nil }
        let slice = String(urlString[range])
        return slice.split(separator: "/").last.map(String.init)
    }

    // MARK: - Scoring & Normalization

    /// How well `candidate` matches `target`, 0 to 100. Both are raw text: the edition check
    /// needs the spaces that `normalize` takes out.
    private func matchScore(candidate: String, target rawTarget: String) -> Int {
        let lowerCand = candidate.lowercased()
        let lowerTarg = rawTarget.lowercased()
        let c = normalize(stripNoise(candidate))
        let target = normalize(rawTarget)
        guard !c.isEmpty && !target.isEmpty else { return 0 }
        // Reject edition mismatches (e.g. "Taylor's Version", "Live", "Remix", "Acoustic", "Karaoke"),
        // as whole words, so "Oliver", "Alive" and "Delivery" don't count as live.
        if c.contains("taylorsversion") != target.contains("taylorsversion") { return 0 }
        let candidateWords = words(stripNoise(candidate))
        let targetWords = words(rawTarget)
        for marker in ["live", "remix", "acoustic", "instrumental", "karaoke"]
        where candidateWords.contains(marker) != targetWords.contains(marker) {
            return 0
        }
        // Reject compilation albums unless the target itself is one.
        if (lowerCand.contains("various artists") || lowerCand.contains("greatest hits")) &&
            !(lowerTarg.contains("various") || lowerTarg.contains("greatest")) {
            return 0
        }
        if c == target { return 100 }
        if c.contains(target) || target.contains(c) {
            let ratio = Double(min(c.count, target.count)) / Double(max(c.count, target.count))
            guard ratio >= 0.72 else { return 0 }
            return Int(65 + ratio * 30)
        }
        return 0
    }

    private func primaryArtist(_ artist: String) -> String {
        let separators = [" & ", ", ", " feat. ", " ft. ", " x ", " • "]
        var s = artist
        for sep in separators {
            if let range = s.range(of: sep, options: .caseInsensitive) {
                s = String(s[..<range.lowerBound])
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripNoise(_ s: String) -> String {
        let pattern = #"\s*[\(\[](?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|audio|visualizer|feat\.?[^\)\]]*|ft\.?[^\)\]]*)[\)\]]"#
        return s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Web Player Token

    /// One token scrape at a time; concurrent callers wait for it.
    private func webPlayerToken() async -> String? {
        if let running = tokenTask { return await running.value }
        let task = Task { await self.fetchToken() }
        tokenTask = task
        let token = await task.value
        tokenTask = nil
        return token
    }

    private func fetchToken() async -> String? {
        let now = Date()
        if let token = cachedToken, tokenExpiry > now.addingTimeInterval(60) {
            return token
        }
        if now < retryTokenAfter {
            return nil
        }

        guard let browseURL = URL(string: "https://music.apple.com/us/browse") else { return nil }
        var browseReq = URLRequest(url: browseURL)
        browseReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (htmlData, _) = try? await session.data(for: browseReq),
              let html = String(data: htmlData, encoding: .utf8) else {
            retryTokenAfter = now.addingTimeInterval(300)
            return nil
        }

        let scriptRegex = try? NSRegularExpression(pattern: #"/assets/index[^"']+\.js"#)
        let matches = scriptRegex?.matches(in: html, range: NSRange(html.startIndex..., in: html)) ?? []
        let paths = matches.compactMap { m -> String? in
            Range(m.range, in: html).map { String(html[$0]) }
        }

        let jwtRegex = try? NSRegularExpression(pattern: #"ey[A-Za-z0-9_-]+\.ey[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#)

        for path in paths.prefix(4) {
            guard let jsURL = URL(string: "https://music.apple.com\(path)") else { continue }
            var jsReq = URLRequest(url: jsURL)
            jsReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            guard let (jsData, _) = try? await session.data(for: jsReq),
                  let js = String(data: jsData, encoding: .utf8) else { continue }

            let jwtMatches = jwtRegex?.matches(in: js, range: NSRange(js.startIndex..., in: js)) ?? []
            for m in jwtMatches {
                guard let r = Range(m.range, in: js) else { continue }
                let jwt = String(js[r])
                if let exp = jwtExpiry(jwt), exp > now {
                    cachedToken = jwt
                    tokenExpiry = exp
                    return jwt
                }
            }
        }

        retryTokenAfter = now.addingTimeInterval(300)
        return nil
    }

    private func jwtExpiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? TimeInterval else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    private func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
    }

    private func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }
}
