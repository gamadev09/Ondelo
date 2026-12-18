import Foundation
import Observation

/// Listen Together: a party on the same server and protocol as the Android
/// app, so phones of both kinds can share one. Create or join over REST
/// (`/api/parties`), then a WebSocket (`/ws/parties/<code>`) carries
/// `control` frames out and `welcome` / `state` / `members` frames in. The
/// server's playback state is the truth; this side follows it, correcting
/// drift over 1.2 s. Port of the Android `ListenTogether` + `PartySync`.
@MainActor
@Observable
final class ListenTogether {
    static let shared = ListenTogether()
    static let defaultServer = "https://api.bitchord.kushagrasingh.in"

    enum Connection: String { case off, connecting, live }

    struct Member: Identifiable, Hashable {
        var id: String
        var name: String
        var isHost: Bool
        var connected: Bool
    }

    struct Track: Hashable {
        var videoId: String
        var title: String
        var artist: String
        var thumbnailUrl: String?
        var durationMs: Int?
    }

    struct Playback: Equatable {
        var seq = 0
        var track: Track?
        var isPlaying = false
        var positionMs = 0
        var anchorMs = 0
    }

    var server: String {
        didSet { UserDefaults.standard.set(server, forKey: "partyServer") }
    }
    private(set) var code: String?
    private(set) var members: [Member] = []
    private(set) var youId: String?
    private(set) var hostOnlyControl = false
    private(set) var playback = Playback()
    private(set) var connection: Connection = .off
    private(set) var error: String?

    var isInParty: Bool { code != nil }
    var isHost: Bool { members.first { $0.id == youId }?.isHost ?? false }
    var canControl: Bool { !hostOnlyControl || isHost }
    var inviteLink: String? { code.map { "sonora://party/\($0)" } }

    private var token: String?
    private var socket: URLSessionWebSocketTask?
    private var loops: [Task<Void, Never>] = []
    /// Server clock minus ours, from ping round trips.
    private var clockOffsetMs = 0.0
    /// While the server's state is being applied, local changes aren't echoed back.
    private var applying = false

    private let identity: String = {
        if let id = UserDefaults.standard.string(forKey: "partyUserId") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "partyUserId")
        return id
    }()

    private init() {
        server = UserDefaults.standard.string(forKey: "partyServer") ?? Self.defaultServer
        if let saved = UserDefaults.standard.string(forKey: "partyCode"), let token = Keychain.get(account: "partyToken") {
            code = saved
            self.token = token
            connect()
        }
    }

    // MARK: Membership

    func create() async {
        await enter(path: "/api/parties")
    }

    func join(_ input: String) async {
        let cleaned = Self.code(from: input)
        guard !cleaned.isEmpty else {
            error = "Enter a party code."
            return
        }
        await enter(path: "/api/parties/\(cleaned)/join")
    }

    /// A bare code, or the code inside an invite link.
    static func code(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: #"(?:invite|party)/([A-Za-z0-9]+)"#, options: .regularExpression) {
            return String(trimmed[range].split(separator: "/").last ?? "").uppercased()
        }
        return trimmed.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    private func enter(path: String) async {
        error = nil
        connection = .connecting
        let name = AppSettings.shared.displayName.isEmpty ? "\(DeviceName.short) listener" : AppSettings.shared.displayName
        let body: [String: Any] = ["userId": identity, "deviceId": identity, "displayName": name,
                                   "autoplayEnabled": AppSettings.shared.autoplay]
        do {
            let json = try await post(path, body: body)
            guard let code = json["code"].string, let token = json["token"].string else {
                throw InnerTubeError.unplayable(json["message"].string ?? json["error"].string ?? "The party server said no.")
            }
            self.code = code
            self.token = token
            youId = json["you"]["memberId"].string
            UserDefaults.standard.set(code, forKey: "partyCode")
            Keychain.set(token, account: "partyToken")
            applySnapshot(json["party"])
            connect()
            // Starting a party with music on shares it straight away.
            if path == "/api/parties", let song = PlayerController.shared.currentSong {
                localTrackChanged(song, positionMs: Int(PlayerController.shared.currentTime * 1000),
                                  isPlaying: PlayerController.shared.isPlaying)
            }
        } catch {
            connection = .off
            self.error = error.localizedDescription
        }
    }

    func leave() {
        if let code, let token {
            var request = URLRequest(url: URL(string: base + "/api/parties/\(code)/leave")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            Task { _ = try? await URLSession.shared.data(for: request) }
        }
        disconnect()
        code = nil
        token = nil
        members = []
        playback = Playback()
        UserDefaults.standard.removeObject(forKey: "partyCode")
        Keychain.set(nil, account: "partyToken")
    }

    private var base: String {
        var value = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private func post(_ path: String, body: [String: Any]) async throws -> JSON {
        guard let url = URL(string: base + path) else { throw InnerTubeError.unplayable("That server address isn't valid.") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSON(data: data)) ?? JSON(nil)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw InnerTubeError.unplayable("No party with that code.") }
        guard (200..<300).contains(status) else {
            throw InnerTubeError.unplayable(json["message"].string ?? "The party server answered \(status).")
        }
        return json
    }

    // MARK: Socket

    private func connect() {
        disconnect()
        guard let code, let token,
              let url = URL(string: base.replacingOccurrences(of: "https://", with: "wss://")
                  .replacingOccurrences(of: "http://", with: "ws://") + "/ws/parties/\(code)") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        connection = .connecting
        task.resume()
        loops = [
            Task { [weak self] in await self?.receiveLoop(task) },
            Task { [weak self] in
                while !Task.isCancelled {
                    self?.send(["type": "ping", "clientMs": Self.nowMs()])
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard let self, self.connection == .live else { continue }
                    self.send(["type": "report", "positionMs": Int(PlayerController.shared.currentTime * 1000),
                               "isPlaying": PlayerController.shared.isPlaying])
                }
            },
        ]
    }

    private func disconnect() {
        loops.forEach { $0.cancel() }
        loops = []
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connection = .off
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        var backoff: UInt64 = 1
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                backoff = 1
                if case .string(let text) = message { onFrame(text) }
            } catch {
                guard !Task.isCancelled, code != nil else { return }
                connection = .connecting
                try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                backoff = min(backoff * 2, 30)
                connect()
                return
            }
        }
    }

    private func send(_ frame: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    private static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func onFrame(_ text: String) {
        let received = Self.nowMs()
        guard let frame = try? JSON(data: Data(text.utf8)) else { return }
        switch frame["type"].string {
        case "welcome":
            connection = .live
            error = nil
            if let you = frame["you"]["memberId"].string { youId = you }
            applySnapshot(frame["party"])
        case "pong":
            guard let sent = frame["clientMs"].int, let serverMs = frame["serverMs"].int else { return }
            clockOffsetMs = Double(serverMs) - Double(sent + received) / 2
        case "state":
            connection = .live
            applyPlayback(frame["playback"])
        case "members":
            members = frame["members"].array.map(Self.member)
        case "error":
            error = frame["message"].string ?? frame["error"].string
        case "ended", "kicked", "closed":
            leave()
            error = "The party ended."
        default:
            break
        }
    }

    private static func member(_ json: JSON) -> Member {
        Member(id: json["memberId"].string ?? UUID().uuidString, name: json["displayName"].string ?? "Listener",
               isHost: json["isHost"].raw as? Bool ?? false, connected: json["connected"].raw as? Bool ?? false)
    }

    private func applySnapshot(_ party: JSON) {
        guard party.exists else { return }
        members = party["members"].array.map(Self.member)
        hostOnlyControl = party["hostOnlyControl"].raw as? Bool ?? false
        if let serverMs = party["serverMs"].int { clockOffsetMs = Double(serverMs - Self.nowMs()) }
        applyPlayback(party["playback"])
    }

    // MARK: Following the party

    private func applyPlayback(_ json: JSON) {
        guard json.exists else { return }
        let seq = json["seq"].int ?? 0
        guard seq >= playback.seq else { return }
        let track = json["track"]["videoId"].string.map {
            Track(videoId: $0, title: json["track"]["title"].string ?? "", artist: json["track"]["artist"].string ?? "",
                  thumbnailUrl: json["track"]["thumbnailUrl"].string, durationMs: json["track"]["durationMs"].int)
        }
        playback = Playback(seq: seq, track: track, isPlaying: json["isPlaying"].raw as? Bool ?? false,
                            positionMs: json["positionMs"].int ?? 0, anchorMs: json["anchorMs"].int ?? 0)
        follow()
    }

    /// Where the party is right now, in seconds.
    private var partyPosition: Double {
        guard playback.isPlaying, playback.anchorMs > 0 else { return Double(playback.positionMs) / 1000 }
        let serverNow = Double(Self.nowMs()) + clockOffsetMs
        return (Double(playback.positionMs) + max(0, serverNow - Double(playback.anchorMs))) / 1000
    }

    private func follow() {
        guard let track = playback.track else { return }
        let player = PlayerController.shared
        applying = true
        defer { applying = false }
        if player.currentSong?.videoId != track.videoId {
            var song = Song(videoId: track.videoId, title: track.title, artist: track.artist)
            song.thumbnailUrl = track.thumbnailUrl
            if let ms = track.durationMs { song.durationText = String(format: "%d:%02d", ms / 60_000, ms / 1000 % 60) }
            player.playFromParty(song, at: partyPosition, playing: playback.isPlaying)
            return
        }
        if playback.isPlaying != player.isPlaying {
            playback.isPlaying ? player.resume() : player.pause()
        }
        if abs(player.currentTime - partyPosition) > 1.2 { player.seek(to: partyPosition) }
    }

    // MARK: Local changes

    func localTrackChanged(_ song: Song, positionMs: Int = 0, isPlaying: Bool = true) {
        guard isInParty, !applying, canControl, song.isYouTube else { return }
        var track: [String: Any] = ["videoId": song.videoId, "title": song.title, "artist": song.artist]
        if let thumbnail = song.thumbnailUrl { track["thumbnailUrl"] = thumbnail }
        if let seconds = song.durationSeconds { track["durationMs"] = Int(seconds * 1000) }
        send(["type": "control", "action": "setTrack", "track": track, "positionMs": positionMs, "isPlaying": isPlaying])
    }

    func localPlayPause(_ playing: Bool, positionMs: Int) {
        guard isInParty, !applying, canControl else { return }
        send(["type": "control", "action": playing ? "play" : "pause", "positionMs": positionMs])
    }

    func localSeek(_ positionMs: Int) {
        guard isInParty, !applying, canControl else { return }
        send(["type": "control", "action": "seek", "positionMs": positionMs])
    }

    func setHostOnlyControl(_ enabled: Bool) {
        send(["type": "control", "action": "setHostOnlyControl", "enabled": enabled])
        hostOnlyControl = enabled
    }

    func kick(_ member: Member) {
        send(["type": "control", "action": "kick", "memberId": member.id])
    }
}
