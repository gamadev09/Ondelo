import CryptoKit
import Foundation
import Observation

/// Last.fm and ListenBrainz scrobbling with the usual rule: a track counts
/// once it's longer than 30 s and half of it (or 4 minutes) has played.
/// "Now playing" is sent when a track starts. Port of the Android scrobbler
/// settings (`lastfm*`, `listenBrainz*`, `scrobbleDelayPercent`).
@MainActor
@Observable
final class Scrobbler {
    static let shared = Scrobbler()

    var lastfmEnabled: Bool { didSet { UserDefaults.standard.set(lastfmEnabled, forKey: "lastfmEnabled") } }
    var listenBrainzEnabled: Bool { didSet { UserDefaults.standard.set(listenBrainzEnabled, forKey: "listenBrainzEnabled") } }
    var primaryArtistOnly: Bool { didSet { UserDefaults.standard.set(primaryArtistOnly, forKey: "scrobblePrimaryArtistOnly") } }
    private(set) var lastfmUsername: String? = UserDefaults.standard.string(forKey: "lastfmUsername")
    private(set) var lastError: String?
    private(set) var scrobbledCount = UserDefaults.standard.integer(forKey: "scrobbledCount")

    private var track: Song?
    private var startedAt = Date()
    private var listened: Double = 0
    private var lastPosition: Double = 0
    private var sent = false

    private init() {
        lastfmEnabled = UserDefaults.standard.bool(forKey: "lastfmEnabled")
        listenBrainzEnabled = UserDefaults.standard.bool(forKey: "listenBrainzEnabled")
        primaryArtistOnly = UserDefaults.standard.bool(forKey: "scrobblePrimaryArtistOnly")
    }

    // MARK: Playback hooks

    func trackStarted(_ song: Song) {
        track = song
        startedAt = Date()
        listened = 0
        lastPosition = 0
        sent = false
        Task { await nowPlaying(song) }
    }

    /// Counts real listening time (seeks don't count).
    func progress(_ position: Double, duration: Double) {
        let delta = position - lastPosition
        if delta > 0, delta < 2 { listened += delta }
        lastPosition = position
        guard !sent, let track, duration > 30 else { return }
        if listened >= min(duration / 2, 240) {
            sent = true
            let started = startedAt
            Task { await scrobble(track, startedAt: started, duration: duration) }
        }
    }

    func trackFinished() { track = nil }

    private func artist(_ song: Song) -> String {
        primaryArtistOnly ? LyricsQuery.primaryArtist(song.artist) : song.artist
    }

    // MARK: Last.fm

    private var apiKey: String { Keychain.get(account: "lastfmApiKey") ?? "" }
    private var secret: String { Keychain.get(account: "lastfmSecret") ?? "" }
    private var session: String? { Keychain.get(account: "lastfmSession") }

    /// Signs in with an API account's key and secret (from last.fm/api/account/create).
    func signInLastfm(username: String, password: String, apiKey: String, secret: String) async throws {
        Keychain.set(apiKey.trimmingCharacters(in: .whitespaces), account: "lastfmApiKey")
        Keychain.set(secret.trimmingCharacters(in: .whitespaces), account: "lastfmSecret")
        let json = try await lastfm(["method": "auth.getMobileSession", "username": username, "password": password])
        guard let key = json["session"]["key"].string else {
            throw InnerTubeError.unplayable(json["message"].string ?? "Last.fm didn't accept that.")
        }
        Keychain.set(key, account: "lastfmSession")
        lastfmUsername = json["session"]["name"].string ?? username
        UserDefaults.standard.set(lastfmUsername, forKey: "lastfmUsername")
        lastfmEnabled = true
    }

    func signOutLastfm() {
        Keychain.set(nil, account: "lastfmSession")
        lastfmUsername = nil
        UserDefaults.standard.removeObject(forKey: "lastfmUsername")
        lastfmEnabled = false
    }

    private func lastfm(_ params: [String: String]) async throws -> JSON {
        var all = params
        all["api_key"] = apiKey
        if let session, params["method"] != "auth.getMobileSession" { all["sk"] = session }
        let signature = all.keys.sorted().map { $0 + all[$0]! }.joined() + secret
        all["api_sig"] = Insecure.MD5.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
        all["format"] = "json"
        var request = URLRequest(url: URL(string: "https://ws.audioscrobbler.com/2.0/")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        request.httpBody = all.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSON(data: data)
    }

    // MARK: ListenBrainz

    var listenBrainzToken: String {
        get { Keychain.get(account: "listenBrainzToken") ?? "" }
        set { Keychain.set(newValue.trimmingCharacters(in: .whitespaces), account: "listenBrainzToken") }
    }

    private func listenBrainz(_ type: String, _ song: Song, at: Date?, duration: Double?) async throws {
        var metadata: [String: Any] = ["artist_name": artist(song), "track_name": song.title]
        if let album = song.albumName { metadata["release_name"] = album }
        var info: [String: Any] = ["media_player": "Sonora", "submission_client": "Sonora iOS",
                                   "music_service": song.isYouTube ? "music.youtube.com" : song.source.rawValue]
        if let duration { info["duration_ms"] = Int(duration * 1000) }
        if song.isYouTube { info["origin_url"] = "https://music.youtube.com/watch?v=\(song.videoId)" }
        metadata["additional_info"] = info
        var listen: [String: Any] = ["track_metadata": metadata]
        if let at { listen["listened_at"] = Int(at.timeIntervalSince1970) }
        var request = URLRequest(url: URL(string: "https://api.listenbrainz.org/1/submit-listens")!)
        request.httpMethod = "POST"
        request.setValue("Token \(listenBrainzToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["listen_type": type, "payload": [listen]])
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw InnerTubeError.unplayable("ListenBrainz refused the token.") }
        guard (200..<300).contains(status) else { throw InnerTubeError.http(status) }
    }

    func checkListenBrainzToken() async -> String? {
        var request = URLRequest(url: URL(string: "https://api.listenbrainz.org/1/validate-token")!)
        request.setValue("Token \(listenBrainzToken)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: request), let json = try? JSON(data: data),
              json["valid"].raw as? Bool == true else { return nil }
        return json["user_name"].string
    }

    // MARK: Sending

    private func nowPlaying(_ song: Song) async {
        if lastfmEnabled, session != nil {
            _ = try? await lastfm(["method": "track.updateNowPlaying", "artist": artist(song), "track": song.title,
                                   "album": song.albumName ?? ""].filter { !$0.value.isEmpty })
        }
        if listenBrainzEnabled, !listenBrainzToken.isEmpty {
            try? await listenBrainz("playing_now", song, at: nil, duration: song.durationSeconds)
        }
    }

    private func scrobble(_ song: Song, startedAt: Date, duration: Double) async {
        var failed: String?
        if lastfmEnabled, session != nil {
            do {
                let json = try await lastfm(["method": "track.scrobble", "artist": artist(song), "track": song.title,
                                             "timestamp": String(Int(startedAt.timeIntervalSince1970)),
                                             "duration": String(Int(duration)), "album": song.albumName ?? ""]
                    .filter { !$0.value.isEmpty })
                if let message = json["message"].string { failed = "Last.fm: \(message)" }
            } catch {
                failed = "Last.fm: \(error.localizedDescription)"
            }
        }
        if listenBrainzEnabled, !listenBrainzToken.isEmpty {
            do {
                try await listenBrainz("single", song, at: startedAt, duration: duration)
            } catch {
                failed = "ListenBrainz: \(error.localizedDescription)"
            }
        }
        lastError = failed
        if failed == nil, lastfmEnabled || listenBrainzEnabled {
            scrobbledCount += 1
            UserDefaults.standard.set(scrobbledCount, forKey: "scrobbledCount")
        }
    }
}
