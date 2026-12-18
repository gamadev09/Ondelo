import AVFoundation
import CommonCrypto
import Foundation
import Observation

/// Music that doesn't come from YouTube Music: files imported onto the
/// iPhone, a WebDAV server, JioSaavn, and addon servers (the Android
/// `/manifest.json` + `/search` + `/stream/{id}` protocol).
///
/// Ids carry their source as a prefix (`local:`, `dav:`, `saavn:`,
/// `addon:<n>:`), so a `Song` from any of them plays, queues, downloads and
/// lands in history like any other. Port of the Android `SourceRegistry`.
enum SourceRegistry {
    /// Gets a non-YouTube [song] onto disk and returns the file.
    static func fileURL(for song: Song, cache: URL) async throws -> URL {
        switch song.source {
        case .local:
            guard let url = await LocalLibrary.shared.fileURL(for: song) else { throw InnerTubeError.unplayable("This file was removed.") }
            return url
        case .webdav:
            if FileManager.default.fileExists(atPath: cache.path) { return cache }
            try await WebDAV.shared.download(path: song.sourceURL ?? "", to: cache)
            return cache
        case .jiosaavn:
            if FileManager.default.fileExists(atPath: cache.path) { return cache }
            let id = String(song.videoId.dropFirst("saavn:".count))
            guard let stream = await JioSaavn.streamURL(id: id) else { throw InnerTubeError.noStream }
            try await plainDownload(stream, to: cache)
            return cache
        case .addon:
            throw InnerTubeError.noStream
        case .youtube:
            throw InnerTubeError.noStream
        }
    }

    /// An addon track's stream, or a YouTube song's better-quality twin.
    static func plainDownload(_ url: URL, to destination: URL, headers: [String: String] = [:]) async throws {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw InnerTubeError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// For "Prefer higher quality": a 320 kbps JioSaavn twin of a YouTube
    /// song (same title and artist, within 3 s), fetched to [cache].
    static func higherQualityTwin(of song: Song, cache: URL) async -> URL? {
        guard let seconds = song.durationSeconds,
              let match = await JioSaavn.search("\(LyricsQuery.title(song.title)) \(LyricsQuery.primaryArtist(song.artist))")
                .first(where: { candidate in
                    guard let d = candidate.durationSeconds, abs(d - seconds) <= 3 else { return false }
                    return LyricsQuery.normalized(LyricsQuery.title(candidate.title)) == LyricsQuery.normalized(LyricsQuery.title(song.title))
                }),
              let stream = await JioSaavn.streamURL(id: String(match.videoId.dropFirst("saavn:".count))),
              stream.absoluteString.contains("_320") else { return nil }
        do {
            try await plainDownload(stream, to: cache)
            return cache
        } catch {
            return nil
        }
    }
}

// MARK: - On this iPhone

/// Audio files imported from Files (including SMB shares and cloud drives
/// mounted there), copied into the app's own Music folder.
@MainActor
@Observable
final class LocalLibrary {
    static let shared = LocalLibrary()

    /// Copied into the app.
    private var imported: [Song] = []
    /// Played from where they are: songs in folders the Mac app watches.
    var linked: [Song] = []
    var songs: [Song] { imported + linked }
    private let folder: URL = {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private var index: URL { folder.appendingPathComponent("library.json") }

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "alac", "mp4"]

    private init() {
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([Song].self, from: data) {
            imported = saved.filter { song in song.localFile.map { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? false }
        }
    }

    func fileURL(for song: Song) -> URL? {
        guard let name = songs.first(where: { $0.videoId == song.videoId })?.localFile ?? song.localFile else { return nil }
        let url = name.hasPrefix("/") ? URL(fileURLWithPath: name) : folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies picked files in and reads their tags.
    func importFiles(_ urls: [URL]) async {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard Self.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let id = UUID().uuidString
            let name = "\(id).\(url.pathExtension.lowercased())"
            let destination = folder.appendingPathComponent(name)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                playbackLog.error("import failed: \(error.localizedDescription, privacy: .public)")
                continue
            }
            var song = await Self.describe(destination, fallbackTitle: url.deletingPathExtension().lastPathComponent,
                                           artwork: artworkFile(id: id))
            song.videoId = "local:\(id)"
            song.localFile = name
            imported.append(song)
        }
        save()
    }

    /// Songs in watched folders are the owner's own files, so only imported copies are deleted.
    func remove(_ song: Song) {
        guard !isLinked(song) else { return }
        if let url = fileURL(for: song) { try? FileManager.default.removeItem(at: url) }
        if let art = artworkURL(for: song) { try? FileManager.default.removeItem(at: art) }
        imported.removeAll { $0.videoId == song.videoId }
        save()
    }

    func isLinked(_ song: Song) -> Bool { song.localFile?.hasPrefix("/") == true }

    func artworkFile(id: String) -> URL { folder.appendingPathComponent(id + ".jpg") }

    func artworkURL(for song: Song) -> URL? {
        guard song.source == .local else { return nil }
        let url = artworkFile(id: String(song.videoId.dropFirst("local:".count)))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func save() {
        if let data = try? JSONEncoder().encode(imported) { try? data.write(to: index, options: .atomic) }
    }

    /// Title, artist, album, length and cover (saved as [art]) from the file's own tags.
    static func describe(_ url: URL, fallbackTitle: String, artwork art: URL) async -> Song {
        let asset = AVURLAsset(url: url)
        var title = fallbackTitle
        var artist = "Unknown artist"
        var album: String?
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle: if let v = try? await item.load(.stringValue), !v.isEmpty { title = v }
                case .commonKeyArtist: if let v = try? await item.load(.stringValue), !v.isEmpty { artist = v }
                case .commonKeyAlbumName: album = try? await item.load(.stringValue)
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue) {
                        try? data.write(to: art)
                    }
                default: break
                }
            }
        }
        var song = Song(videoId: "", title: title, artist: artist)
        song.albumName = album
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            song.durationText = String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
        if FileManager.default.fileExists(atPath: art.path) { song.thumbnailUrl = art.absoluteString }
        return song
    }
}

// MARK: - WebDAV

/// Browse and play a WebDAV share (Nextcloud, a NAS, …) with basic auth.
/// The password lives in the Keychain.
actor WebDAV {
    static let shared = WebDAV()

    struct Entry: Identifiable, Hashable {
        var path: String
        var name: String
        var isFolder: Bool
        var size: Int?
        var id: String { path }
    }

    private static let keychainAccount = "webdav"

    var isConfigured: Bool { !(UserDefaults.standard.string(forKey: "webdavUrl") ?? "").isEmpty }

    static func configure(url: String, username: String, password: String) {
        UserDefaults.standard.set(url.trimmingCharacters(in: .whitespaces), forKey: "webdavUrl")
        UserDefaults.standard.set(username, forKey: "webdavUsername")
        Keychain.set(password, account: keychainAccount)
    }

    static var savedURL: String { UserDefaults.standard.string(forKey: "webdavUrl") ?? "" }
    static var savedUsername: String { UserDefaults.standard.string(forKey: "webdavUsername") ?? "" }

    private func base() throws -> URL {
        guard let url = URL(string: Self.savedURL), url.scheme?.hasPrefix("http") == true else {
            throw InnerTubeError.unplayable("Set up WebDAV in Settings first.")
        }
        return url
    }

    private func authorize(_ request: inout URLRequest) {
        let password = Keychain.get(account: Self.keychainAccount) ?? ""
        let token = Data("\(Self.savedUsername):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
    }

    private func url(for path: String) throws -> URL {
        let root = try base()
        guard !path.isEmpty else { return root }
        if let absolute = URL(string: path), absolute.scheme != nil { return absolute }
        var components = URLComponents(url: root, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path.hasPrefix("/") ? path : components.percentEncodedPath + path
        return components.url ?? root
    }

    /// One level of a folder (`PROPFIND`, depth 1).
    func list(_ path: String = "") async throws -> [Entry] {
        var request = URLRequest(url: try url(for: path))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>
        """.utf8)
        authorize(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw InnerTubeError.noStream }
        if http.statusCode == 401 { throw InnerTubeError.unplayable("WebDAV refused the username or password.") }
        guard http.statusCode == 207 || http.statusCode == 200 else { throw InnerTubeError.http(http.statusCode) }
        guard let xml = String(data: data, encoding: .utf8), let tree = TtmlLyrics.tree(xml) else { return [] }
        let requested = request.url?.path ?? ""
        return tree.all("response").compactMap { response -> Entry? in
            guard let href = response.all("href").first?.textContent.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            let decodedPath = href.removingPercentEncoding ?? href
            let hrefPath = URL(string: href)?.path ?? decodedPath
            if hrefPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == requested.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
                return nil
            }
            let isFolder = !response.all("collection").isEmpty
            let name = (decodedPath as NSString).lastPathComponent
            let size = response.all("getcontentlength").first.flatMap { Int($0.textContent.trimmingCharacters(in: .whitespaces)) }
            return Entry(path: href, name: name, isFolder: isFolder, size: size)
        }
        .filter { $0.isFolder || LocalLibrary.audioExtensions.contains(($0.name as NSString).pathExtension.lowercased()) }
        .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    func download(path: String, to destination: URL) async throws {
        var request = URLRequest(url: try url(for: path))
        authorize(&request)
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw InnerTubeError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    nonisolated static func song(for entry: Entry, folderName: String) -> Song {
        let title = (entry.name as NSString).deletingPathExtension
        var song = Song(videoId: "dav:\(entry.path)", title: title, artist: folderName.isEmpty ? "WebDAV" : folderName)
        song.sourceURL = entry.path
        return song
    }
}

// MARK: - JioSaavn

/// JioSaavn's public API, as the Android `JioSaavnService` uses it: search,
/// and a DES-wrapped media URL bumped to 320 kbps where offered.
enum JioSaavn {
    private static let base = "https://www.jiosaavn.com/api.php"

    private static func call(_ params: [String: String]) async -> JSON? {
        var components = URLComponents(string: base)!
        components.queryItems = (["_format": "json", "_marker": "0", "api_version": "4", "ctx": "android"]
            .merging(params) { $1 }).map { URLQueryItem(name: $0, value: $1) }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en-IN,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("explicit_content=1", forHTTPHeaderField: "Cookie")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSON(data: data)
    }

    static func search(_ query: String) async -> [Song] {
        guard let json = await call(["__call": "search.getResults", "q": query, "p": "1", "n": "20"]) else { return [] }
        return json["results"].array.compactMap(song)
    }

    static func song(_ raw: JSON) -> Song? {
        guard let id = raw["id"].string, let title = raw["title"].string else { return nil }
        let info = raw["more_info"]
        let artists = info["artistMap"]["primary_artists"].array.compactMap { $0["name"].string }.joined(separator: ", ")
        var song = Song(videoId: "saavn:\(id)", title: decode(title), artist: artists.isEmpty ? "Unknown artist" : decode(artists))
        song.albumName = info["album"].string.map(decode)
        song.thumbnailUrl = raw["image"].string?
            .replacingOccurrences(of: "150x150", with: "500x500").replacingOccurrences(of: "50x50", with: "500x500")
            .replacingOccurrences(of: "http://", with: "https://")
        if let seconds = info["duration"].int { song.durationText = String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return song
    }

    static func streamURL(id: String) async -> URL? {
        guard let json = await call(["__call": "song.getDetails", "pids": id]) else { return nil }
        let raw = json["songs"].array.first ?? json[id]
        let info = raw["more_info"]
        guard let encrypted = info["encrypted_media_url"].string, var url = decrypt(encrypted) else { return nil }
        if info["320kbps"].string?.lowercased() == "true" {
            url = url.replacingOccurrences(of: #"_(48|96|160)\.(mp4|aac|mp3)"#, with: "_320.$2", options: .regularExpression)
        }
        return URL(string: url.replacingOccurrences(of: "http://", with: "https://"))
    }

    /// DES/ECB/PKCS5 with JioSaavn's fixed key.
    private static func decrypt(_ base64: String) -> String? {
        guard let input = Data(base64Encoded: base64) else { return nil }
        let key = Array("38346591".utf8)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeDES)
        var moved = 0
        let status = input.withUnsafeBytes { bytes in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    key, kCCKeySizeDES, nil, bytes.baseAddress, input.count, &output, output.count, &moved)
        }
        guard status == kCCSuccess else { return nil }
        return String(bytes: output.prefix(moved), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#039;", with: "'")
    }
}

// MARK: - Addons

/// An addon is a plain HTTP server: `/manifest.json`, `/search?q=` and
/// `/stream/{id}` answering JSON. Port of the Android `AddonClient`
/// (without its auth handshake).
@MainActor
@Observable
final class Addons {
    static let shared = Addons()

    struct Addon: Codable, Identifiable, Hashable {
        var id: String
        var name: String
        var baseURL: String
        /// The quality to ask it for; its best when nil.
        var quality: String?
    }

    private(set) var installed: [Addon] = []
    /// What each addon's manifest offers, by id, once it has been read.
    private(set) var policies: [String: AddonStreams.Policy] = [:]
    /// Addons that said "too many requests", and until when to leave them alone.
    private var resting: [String: Date] = [:]
    /// Songs no addon has.
    private var misses: Set<String> = []

    static let atmosLabel = "Dolby Atmos"
    /// Asked for, and playing here: a network speaker gets stereo.
    static var atmosWelcome: Bool { AppSettings.shared.dolbyAtmos && PlayerController.shared.remoteName == nil }

    private init() {
        if let data = UserDefaults.standard.data(forKey: "addons"), let saved = try? JSONDecoder().decode([Addon].self, from: data) {
            installed = saved
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(installed) { UserDefaults.standard.set(data, forKey: "addons") }
    }

    /// Reads the manifest at [address] and adds the addon.
    func add(_ address: String) async throws {
        var base = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/manifest.json") { base = String(base.dropLast("/manifest.json".count)) }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/manifest.json"), url.scheme?.hasPrefix("http") == true else {
            throw InnerTubeError.unplayable("That is not a usable address.")
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let manifest = try JSON(data: data)
        guard let id = manifest["id"].string, !id.isEmpty else {
            throw InnerTubeError.unplayable("That URL answered, but not with an addon manifest.")
        }
        installed.removeAll { $0.id == id }
        installed.append(Addon(id: id, name: manifest["name"].string ?? id, baseURL: base))
        save()
    }

    func remove(_ addon: Addon) {
        installed.removeAll { $0.id == addon.id }
        save()
    }

    func setQuality(_ quality: String?, of addon: Addon) {
        guard let index = installed.firstIndex(where: { $0.id == addon.id }) else { return }
        installed[index].quality = quality
        save()
    }

    /// Reads what the addon offers, once a session.
    func loadPolicy(_ addon: Addon) async {
        guard policies[addon.id] == nil, let policy = await AddonStreams.policy(for: addon.baseURL) else { return }
        policies[addon.id] = policy
    }

    private var usable: [Addon] { installed.filter { (resting[$0.id] ?? .distantPast) < .now } }

    /// Whether any addon may serve a better copy right now.
    var canImprove: Bool { !installed.isEmpty }

    /// The same recording as YouTube's [song], at its best, from the first addon that has it.
    func betterCopy(of song: Song, seconds: Double, atmos: Bool) async throws -> AddonStreams.Answer? {
        guard !misses.contains(song.videoId) else { return nil }
        let query = "\(LyricsQuery.title(song.title)) \(LyricsQuery.primaryArtist(song.artist))"
        var complete = true
        for addon in usable {
            do {
                let matches = RecordingMatch.ranked(try await rows(query, in: addon, atmos: atmos), for: song, seconds: seconds)
                func rank(_ row: Song) -> Int {
                    switch row.sourceQuality {
                    case Self.atmosLabel: atmos ? 3 : 0
                    case "Hi-Res Lossless": 2
                    case "Lossless": 1
                    default: 0
                    }
                }
                // The best mix; between equals, the closest match.
                guard let best = matches.enumerated().max(by: { (rank($0.element), -$0.offset) < (rank($1.element), -$1.offset) })?.element else { continue }
                return try await stream(for: best, atmos: atmos && best.sourceQuality == Self.atmosLabel)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                complete = false
                playbackLog.info("\(addon.name, privacy: .public) has no better copy of \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        if complete { misses.insert(song.videoId) }
        return nil
    }

    private func get(_ url: URL, from addon: Addon) async throws -> JSON {
        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status == 429 { resting[addon.id] = .now + 60 }
        if status == 404 { throw InnerTubeError.noStream }
        guard (200..<300).contains(status) else { throw InnerTubeError.unplayable("\(addon.name) answered HTTP \(status).") }
        return try JSON(data: data)
    }

    func search(_ query: String, in addon: Addon) async -> [Song] {
        (try? await rows(query, in: addon, atmos: Self.atmosWelcome)) ?? []
    }

    private func rows(_ query: String, in addon: Addon, atmos: Bool) async throws -> [Song] {
        guard var components = URLComponents(string: addon.baseURL + "/search") else { return [] }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
            + (await AddonStreams.settingsQuery(for: addon.baseURL, picked: addon.quality, atmos: atmos))
        guard let url = components.url else { return [] }
        return try await get(url, from: addon)["tracks"].array.compactMap { track in
            guard let id = track["id"].string, let title = track["title"].string else { return nil }
            var song = Song(videoId: "addon:\(addon.id):\(id)", title: title, artist: track["artist"].string ?? "")
            song.albumName = track["album"].string
            song.thumbnailUrl = track["artworkURL"].string ?? track["albumArtworkURL"].string
            if let d = track["duration"].double { song.durationText = String(format: "%d:%02d", Int(d) / 60, Int(d) % 60) }
            song.sourceURL = addon.baseURL
            song.sourceQuality = Self.offered(track)
            return song
        }
    }

    /// The quality a search row says it has.
    private static func offered(_ track: JSON) -> String? {
        let tier = [track["audioQuality"].string, track["format"].string].compactMap { $0 }.joined(separator: " ")
        let modes = [track["audioMode"].string].compactMap { $0 } + track["audioModes"].array.compactMap(\.string)
        if track["atmos"].bool == true || AddonStreams.saysAtmos(([tier] + modes).joined(separator: " ")) { return atmosLabel }
        if tier.range(of: #"hi[-_ ]?res|24[-_ ]?bit"#, options: [.regularExpression, .caseInsensitive]) != nil { return "Hi-Res Lossless" }
        if tier.range(of: "lossless|flac|alac", options: [.regularExpression, .caseInsensitive]) != nil { return "Lossless" }
        return nil
    }

    /// The addon's stream for an `addon:` song, at the quality picked for it (its best unless changed).
    func stream(for song: Song, atmos: Bool) async throws -> AddonStreams.Answer {
        let parts = song.videoId.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let addon = installed.first(where: { $0.id == parts[1] }),
              let trackId = parts[2].addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))),
              var components = URLComponents(string: "\(addon.baseURL)/stream/\(trackId)") else { throw InnerTubeError.noStream }
        let query = await AddonStreams.settingsQuery(for: addon.baseURL, picked: addon.quality, atmos: atmos)
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw InnerTubeError.noStream }
        return try AddonStreams.answer(from: try await get(url, from: addon))
    }
}
