import CryptoKit
import Foundation

enum InnerTubeError: LocalizedError {
    case http(Int)
    case unplayable(String)
    case noStream
    case notSignedIn

    /// `ErrorStateView` offers to log in when it's given this.
    static let needsAccount = String(localized: "This comes from your YouTube Music account.")

    var errorDescription: String? {
        switch self {
        case .http(401), .notSignedIn: return Self.needsAccount
        case .http(let code): return "YouTube Music answered HTTP \(code)."
        case .unplayable(let reason): return reason
        case .noStream: return "No playable stream was found for this track."
        }
    }
}

/// The YouTube Music `youtubei/v1` client — a Swift port of the shared Kotlin
/// `Innertube` object. Every catalogue call is asked as WEB_REMIX, signed with
/// the session cookie when there is one.
actor InnerTube {
    static let shared = InnerTube()

    static let musicBase = "https://music.youtube.com/youtubei/v1"
    static let musicOrigin = "https://music.youtube.com"
    static let youtubeOrigin = "https://www.youtube.com"
    static let webRemixVersion = "1.20260707.12.00"
    static let webRemixClientId = "67"
    static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// Session cookie from the sign-in web view; nil browses as a guest.
    private(set) var cookie: String?
    private var visitorData: String?
    private var cachedSignatureTimestamp: Int?

    var language: String { Locale.current.language.languageCode?.identifier ?? "en" }
    var region: String { Locale.current.region?.identifier ?? "US" }

    func setCookie(_ value: String?) {
        guard value != cookie else { return }
        cookie = value
        #if os(macOS)
        pageCache.removeAll()
        #endif
        // A visitor id minted for the previous session is not bound to this one.
        visitorData = nil
    }

    var isSignedIn: Bool { cookie != nil }

    // MARK: Visitor data

    /// Google's per-session visitor id. A `player` request without one is
    /// answered with URLs that refuse every real read, so it is fetched
    /// deliberately rather than hoped for.
    func ensureVisitorData() async -> String? {
        if let visitorData { return visitorData }
        var request = URLRequest(url: URL(string: "https://www.youtube.com/sw.js_data")!)
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        let result = try? await session.data(for: request)
        let body = result.flatMap { String(data: $0.0, encoding: .utf8) } ?? ""
        guard let range = body.range(of: #"Cg[A-Za-z0-9_%-]{40,}"#, options: .regularExpression) else {
            playbackLog.error("visitor data missing: status \((result?.1 as? HTTPURLResponse)?.statusCode ?? -1) body \(body.prefix(200), privacy: .public)")
            return nil
        }
        visitorData = String(body[range])
        return visitorData
    }

    // MARK: Catalogue

    func browse(_ browseId: String, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["browseId": browseId]
        if let params { body["params"] = params }
        #if os(macOS)
        // Back and Forward rebuild their page, so a page seen in the last few minutes is kept.
        let key = "\(browseId)|\(params ?? "")"
        if let hit = pageCache[key], Date().timeIntervalSince(hit.at) < 300 { return hit.page }
        let page = try await postMusic("browse", body: body)
        if pageCache.count > 60 { pageCache.removeAll() }
        pageCache[key] = (Date(), page)
        return page
        #else
        return try await postMusic("browse", body: body)
        #endif
    }

    #if os(macOS)
    private var pageCache: [String: (at: Date, page: JSON)] = [:]
    func forgetPages() { pageCache.removeAll() }
    #endif

    func browseContinuation(_ token: String) async throws -> JSON {
        try await postMusic("browse", body: ["continuation": token],
                            query: ["ctoken": token, "continuation": token, "type": "next"])
    }

    /// The radio queue YouTube Music would play after [videoId].
    func next(videoId: String, playlistId: String? = nil, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["videoId": videoId, "isAudioOnly": true,
                                   "playlistId": playlistId ?? "RDAMVM\(videoId)"]
        if let params { body["params"] = params }
        return try await postMusic("next", body: body)
    }

    /// A watch queue started from a playlist (album, mix, artist shuffle).
    func nextPlaylist(_ playlistId: String, videoId: String? = nil, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["playlistId": playlistId, "isAudioOnly": true]
        if let videoId { body["videoId"] = videoId }
        if let params { body["params"] = params }
        return try await postMusic("next", body: body)
    }

    func search(_ query: String, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["query": query]
        if let params { body["params"] = params }
        // Anonymous so half-typed queries don't land in the account's history.
        return try await postMusic("search", body: body, anonymous: true)
    }

    func searchContinuation(_ token: String) async throws -> JSON {
        try await postMusic("search", body: ["continuation": token],
                            query: ["ctoken": token, "continuation": token, "type": "next"], anonymous: true)
    }

    func searchSuggestions(_ input: String) async throws -> JSON {
        try await postMusic("music/get_search_suggestions", body: ["input": input], anonymous: true)
    }

    /// The lyrics page asked as the Android Music client — the only one YouTube
    /// serves timed lyrics to.
    func browseMobile(_ browseId: String, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["browseId": browseId]
        if let params { body["params"] = params }
        return try await postMusic("browse", body: body, anonymous: true,
                                   client: ("ANDROID_MUSIC", "7.21.50", "21"))
    }

    // MARK: Account actions

    func accountMenu() async throws -> JSON {
        try requireSession()
        return try await postMusic("account/account_menu", body: [:])
    }

    func like(_ videoId: String, liked: Bool) async throws {
        try requireSession()
        _ = try await postMusic(liked ? "like/like" : "like/removelike", body: ["target": ["videoId": videoId]])
    }

    func savePlaylist(_ playlistId: String, saved: Bool) async throws {
        try requireSession()
        let id = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        _ = try await postMusic(saved ? "like/like" : "like/removelike", body: ["target": ["playlistId": id]])
    }

    func subscribe(_ channelId: String, subscribed: Bool) async throws {
        try requireSession()
        _ = try await postMusic(subscribed ? "subscription/subscribe" : "subscription/unsubscribe",
                                body: ["channelIds": [channelId]])
    }

    /// Creates a playlist on the account; returns its id (without `VL`).
    func createPlaylist(title: String, description: String = "", privacy: String = "PRIVATE",
                        videoIds: [String] = []) async throws -> String {
        try requireSession()
        var body: [String: Any] = ["title": title, "description": description, "privacyStatus": privacy]
        if !videoIds.isEmpty { body["videoIds"] = videoIds }
        let json = try await postMusic("playlist/create", body: body)
        guard let id = json["playlistId"].string ?? json.findString("playlistId") else {
            throw InnerTubeError.unplayable("The playlist was created but YouTube Music returned no id.")
        }
        return id
    }

    func deletePlaylist(_ playlistId: String) async throws {
        try requireSession()
        _ = try await postMusic("playlist/delete", body: ["playlistId": Self.rawPlaylistId(playlistId)])
    }

    /// Adds songs; returns videoId → setVideoId for the new rows.
    @discardableResult
    func addToPlaylist(_ playlistId: String, videoIds: [String]) async throws -> [String: String] {
        let json = try await editPlaylist(playlistId, actions: videoIds.map {
            ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0, "dedupeOption": "DEDUPE_OPTION_SKIP"]
        })
        var out: [String: String] = [:]
        for result in json["playlistEditResults"].array {
            let added = result["playlistEditVideoAddedResultData"]
            if let v = added["videoId"].string, let s = added["setVideoId"].string { out[v] = s }
        }
        return out
    }

    func removeFromPlaylist(_ playlistId: String, videoId: String, setVideoId: String) async throws {
        _ = try await editPlaylist(playlistId, actions: [
            ["action": "ACTION_REMOVE_VIDEO", "removedVideoId": videoId, "setVideoId": setVideoId],
        ])
    }

    /// Moves the row [setVideoId] to sit before [before] (nil = to the end).
    func movePlaylistItem(_ playlistId: String, setVideoId: String, before: String?) async throws {
        var action: [String: Any] = ["action": "ACTION_MOVE_VIDEO_BEFORE", "setVideoId": setVideoId]
        if let before { action["movedSetVideoIdSuccessor"] = before }
        _ = try await editPlaylist(playlistId, actions: [action])
    }

    func renamePlaylist(_ playlistId: String, title: String) async throws {
        _ = try await editPlaylist(playlistId, actions: [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": title]])
    }

    private func editPlaylist(_ playlistId: String, actions: [[String: Any]]) async throws -> JSON {
        try requireSession()
        let json = try await postMusic("browse/edit_playlist", body: [
            "playlistId": Self.rawPlaylistId(playlistId), "actions": actions,
        ])
        if let status = json["status"].string, status != "STATUS_SUCCEEDED" {
            throw InnerTubeError.unplayable("YouTube Music refused the edit (\(status)).")
        }
        return json
    }

    /// Sends a feedback token — e.g. "Remove from history" on a history row.
    func sendFeedback(_ token: String) async throws {
        try requireSession()
        _ = try await postMusic("feedback", body: ["feedbackTokens": [token]])
    }

    static func rawPlaylistId(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }

    private func requireSession() throws {
        if cookie == nil { throw InnerTubeError.notSignedIn }
    }

    // MARK: Playback tracking (YouTube Music history)

    /// Generates a random 16-character client-playback-nonce tying playback, atr, and watchtime pings together.
    nonisolated static func newCpn() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<16).map { _ in alphabet.randomElement()! })
    }

    /// Extracts YouTube Music's current player `signatureTimestamp` (STS), memoized for the session.
    func signatureTimestamp() async -> Int? {
        if let cachedSignatureTimestamp { return cachedSignatureTimestamp }
        guard let url = URL(string: "\(Self.musicOrigin)/") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        guard let (data, _) = try? await session.data(for: request),
              let html = String(data: data, encoding: .utf8) else { return nil }

        if let sts = Self.firstIntMatch(pattern: #""STS"\s*:\s*(\d+)"#, in: html) {
            cachedSignatureTimestamp = sts
            return sts
        }
        guard let regex = try? NSRegularExpression(pattern: #"(/s/player/[A-Za-z0-9_-]+/[^"']*base\.js)"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let scriptURL = URL(string: Self.musicOrigin + String(html[range])) else { return nil }

        var scriptRequest = URLRequest(url: scriptURL, timeoutInterval: 15)
        scriptRequest.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (scriptData, _) = try? await session.data(for: scriptRequest),
              let script = String(data: scriptData, encoding: .utf8),
              let sts = Self.firstIntMatch(pattern: #"signatureTimestamp:(\d+)"#, in: script) else { return nil }
        cachedSignatureTimestamp = sts
        return sts
    }

    private nonisolated static func firstIntMatch(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    /// Authenticated `player` call used purely to fetch `playbackTracking` URLs for history reporting.
    func playbackTracking(videoId: String, signatureTimestamp: Int?) async throws -> PlaybackTracking? {
        guard cookie != nil else { return nil }
        var cpc: [String: Any] = [
            "html5Preference": "HTML5_PREF_WANTS",
            "referer": "\(Self.musicOrigin)/watch?v=\(videoId)",
        ]
        if let signatureTimestamp { cpc["signatureTimestamp"] = signatureTimestamp }
        let response = try await postMusic("player", body: [
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": cpc],
        ])
        let tracking = response["playbackTracking"]
        guard let playbackUrl = tracking["videostatsPlaybackUrl"]["baseUrl"].string else { return nil }
        return PlaybackTracking(
            playbackUrl: playbackUrl,
            watchtimeUrl: tracking["videostatsWatchtimeUrl"]["baseUrl"].string,
            atrUrl: tracking["atrUrl"]["baseUrl"].string,
            atrAfterSeconds: tracking["atrUrl"]["elapsedMediaTimeSeconds"].int ?? 5
        )
    }

    func pingPlayback(baseUrl: String, cpn: String) async throws -> Int {
        try await pingStats(baseUrl: baseUrl, cpn: cpn, extras: [])
    }

    func pingWatchtime(baseUrl: String, cpn: String, seconds: Int, final: Bool = false) async throws -> Int {
        var extras: [URLQueryItem] = [
            URLQueryItem(name: "st", value: "0"),
            URLQueryItem(name: "et", value: String(seconds)),
            URLQueryItem(name: "cmt", value: String(seconds)),
            URLQueryItem(name: "state", value: final ? "paused" : "playing"),
        ]
        if final { extras.append(URLQueryItem(name: "final", value: "1")) }
        return try await pingStats(baseUrl: baseUrl, cpn: cpn, extras: extras)
    }

    func pingAtr(baseUrl: String, cpn: String) async throws -> Int {
        guard var components = URLComponents(string: baseUrl) else { return 0 }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "cpn", value: cpn))
        components.queryItems = items
        guard let url = components.url else { return 0 }
        var request = URLRequest(url: url, timeoutInterval: 15)
        applyStatsHeaders(to: &request)
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func pingStats(baseUrl: String, cpn: String, extras: [URLQueryItem]) async throws -> Int {
        guard var components = URLComponents(string: baseUrl) else { return 0 }
        var items = components.queryItems ?? []
        items += [
            URLQueryItem(name: "ver", value: "2"),
            URLQueryItem(name: "c", value: "WEB_REMIX"),
            URLQueryItem(name: "cver", value: Self.webRemixVersion),
            URLQueryItem(name: "cpn", value: cpn),
            URLQueryItem(name: "cplayer", value: "UNIPLAYER"),
            URLQueryItem(name: "cbr", value: "Chrome"),
            URLQueryItem(name: "cbrver", value: "141.0.0.0"),
            URLQueryItem(name: "cos", value: "Windows"),
            URLQueryItem(name: "cosver", value: "10.0"),
            URLQueryItem(name: "hl", value: language.replacingOccurrences(of: "-", with: "_")),
            URLQueryItem(name: "cr", value: region),
        ]
        items += extras
        components.queryItems = items
        guard let url = components.url else { return 0 }
        var request = URLRequest(url: url, timeoutInterval: 15)
        applyStatsHeaders(to: &request)
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func applyStatsHeaders(to request: inout URLRequest) {
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(Self.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let cookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            if let auth = Self.authorization(cookie: cookie, origin: Self.musicOrigin) {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        }
    }

    // MARK: Player

    /// A `player` request asked as one of the device clients that answer
    /// without a PO token — see [StreamResolver].
    func player(videoId: String, client: PlayerClient) async throws -> JSON {
        let visitor = await ensureVisitorData()
        var clientContext = client.context
        clientContext["hl"] = language
        clientContext["gl"] = region
        if let visitor { clientContext["visitorData"] = visitor }
        let body: [String: Any] = [
            "context": ["client": clientContext, "user": ["lockedSafetyMode": false]],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
        ]
        var request = URLRequest(url: URL(string: "\(Self.youtubeOrigin)/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(request)
    }

    // MARK: Plumbing

    private func postMusic(
        _ endpoint: String,
        body extras: [String: Any],
        query: [String: String] = [:],
        anonymous: Bool = false,
        client: (name: String, version: String, id: String)? = nil
    ) async throws -> JSON {
        #if os(macOS)
        // Anything that changes the account makes the kept pages out of date.
        defer {
            if ["like/", "playlist/", "subscription/", "browse/edit", "feedback"].contains(where: endpoint.hasPrefix) { forgetPages() }
        }
        #endif
        let visitor = await ensureVisitorData()
        let useCookie = anonymous ? nil : cookie
        let clientName = client?.name ?? "WEB_REMIX"
        let clientVersion = client?.version ?? Self.webRemixVersion

        var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)")!
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false"),
                                 URLQueryItem(name: "hl", value: language)]
            + query.map { URLQueryItem(name: $0.key, value: $0.value) }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(Self.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(client?.id ?? Self.webRemixClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(Locale.preferredLanguages.prefix(3).joined(separator: ","), forHTTPHeaderField: "Accept-Language")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let useCookie {
            request.setValue(useCookie, forHTTPHeaderField: "Cookie")
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            if let auth = Self.authorization(cookie: useCookie, origin: Self.musicOrigin) {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        }

        var clientContext: [String: Any] = ["clientName": clientName, "clientVersion": clientVersion,
                                            "hl": language, "gl": region]
        if let visitor { clientContext["visitorData"] = visitor }
        var body = extras
        body["context"] = [
            "client": clientContext,
            "user": ["lockedSafetyMode": false],
            "request": ["useSsl": true],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(request)
    }

    /// Sends [request], retrying transport failures (not HTTP answers) with backoff.
    private func send(_ request: URLRequest, attempts: Int = 3) async throws -> JSON {
        var delay: UInt64 = 400_000_000
        var lastError: Error = InnerTubeError.noStream
        for attempt in 0..<attempts {
            do {
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    #if DEBUG
                    playbackLog.error("InnerTube HTTP \(code) for \(request.url?.path ?? "", privacy: .public): \(String(decoding: data.prefix(400), as: UTF8.self), privacy: .public)")
                    #endif
                    throw InnerTubeError.http(code)
                }
                return try JSON(data: data)
            } catch let error as InnerTubeError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled || error.code == .timedOut {
                throw error
            } catch {
                lastError = error
                if attempt < attempts - 1 {
                    try await Task.sleep(nanoseconds: delay)
                    delay *= 2
                }
            }
        }
        throw lastError
    }

    /// `SAPISIDHASH` header proving the cookie's owner signed this request.
    static func authorization(cookie: String, origin: String) -> String? {
        let pairs = cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ name: String) -> String? {
            pairs.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
        guard let sapisid = value("SAPISID") ?? value("__Secure-3PAPISID") else { return nil }
        let timestamp = Int(Date().timeIntervalSince1970)
        let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(sapisid) \(origin)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }
}

/// URLs returned by YouTube Music's `playbackTracking` block for account history reporting.
struct PlaybackTracking: Sendable {
    let playbackUrl: String
    let watchtimeUrl: String?
    let atrUrl: String?
    let atrAfterSeconds: Int
}

/// The device identity a `player` request is asked as. Mirrors the Kotlin
/// `PlayerClient` table; these two answer without proof-of-origin tokens.
struct PlayerClient {
    let name: String
    let version: String
    let clientId: String
    let userAgent: String
    let context: [String: Any]

    /// The client NewPipe mints with: HLS for every track, and direct URLs
    /// that serve all ranges without a PO token.
    static let visionOS = PlayerClient(
        name: "VISIONOS", version: "1.02", clientId: "101",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        context: ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple",
                  "deviceModel": "RealityDevice14,1", "osName": "visionOS", "osVersion": "2.0"]
    )

    /// Answers with an HLS manifest, but only for videos — never catalogue tracks.
    static let ios = PlayerClient(
        name: "IOS", version: "21.26.4", clientId: "5",
        userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        context: ["clientName": "IOS", "clientVersion": "21.26.4", "deviceMake": "Apple",
                  "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]
    )

    /// Answers with direct URLs that stop serving after ~1 MB without a PO token.
    static let androidVR = PlayerClient(
        name: "ANDROID_VR", version: "1.65.10", clientId: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        context: ["clientName": "ANDROID_VR", "clientVersion": "1.65.10", "deviceMake": "Oculus",
                  "deviceModel": "Quest 3", "androidSdkVersion": 32, "osName": "Android", "osVersion": "12L"]
    )
}
