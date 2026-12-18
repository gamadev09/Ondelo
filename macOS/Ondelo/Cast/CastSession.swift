import Foundation
import Network

/// Plays on a Chromecast with its built-in media receiver: the CastV2 protocol,
/// JSON inside length-prefixed protobuf messages over TLS.
@MainActor
final class CastSession: RemoteSession {
    private static let app = "CC1AD845"
    private static let sender = "sender-0"
    private static let receiver = "receiver-0"

    private enum Channel {
        static let connection = "urn:x-cast:com.google.cast.tp.connection"
        static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
        static let receiver = "urn:x-cast:com.google.cast.receiver"
        static let media = "urn:x-cast:com.google.cast.media"
    }

    private let connection: NWConnection
    private var base = ""
    private var requestId = 0
    private var transport: String?
    private var appSession: String?
    private var mediaSession: Int?
    /// The song before this one, whose last reports may still be arriving.
    private var staleSession: Int?
    private var heard = Date()
    private var timers: Task<Void, Never>?

    init(name: String, endpoint: NWEndpoint) {
        let tls = NWProtocolTLS.Options()
        // Chromecasts sign their own certificates, so there's no chain to check.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, .main)
        let parameters = NWParameters(tls: tls)
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        connection = NWConnection(to: endpoint, using: parameters)
        super.init(name: name)
    }

    /// Connects and opens the receiver, ready for a song.
    func connect() async throws {
        try await opened()
        guard case .hostPort(let host, _)? = connection.currentPath?.localEndpoint else { throw RemoteError("No network address.") }
        let address = "\(host)".components(separatedBy: "%")[0]
        base = "http://\(address):\(try await server.start())"
        read()
        post(Channel.connection, to: Self.receiver, ["type": "CONNECT", "origin": [String: Any]()])
        post(Channel.receiver, to: Self.receiver, ["type": "LAUNCH", "appId": Self.app])
        for _ in 0..<100 where transport == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let transport else { throw RemoteError("\(name) didn't answer.") }
        post(Channel.connection, to: transport, ["type": "CONNECT", "origin": [String: Any]()])
        timers = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                tick += 1
                if self.mediaSession != nil { self.post(Channel.media, to: transport, ["type": "GET_STATUS"]) }
                if tick % 5 == 0 { self.post(Channel.heartbeat, to: Self.receiver, ["type": "PING"]) }
                if Date().timeIntervalSince(self.heard) > 20 { return self.lost() }
            }
        }
    }

    private func opened() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var waiting: CheckedContinuation<Void, Error>? = continuation
            func finish(_ result: Result<Void, Error>) {
                waiting?.resume(with: result)
                waiting = nil
            }
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    switch state {
                    case .ready: finish(.success(()))
                    case .failed(let error):
                        finish(.failure(error))
                        self?.lost()
                    case .cancelled: finish(.failure(CancellationError()))
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
            Task {
                try? await Task.sleep(for: .seconds(6))
                if waiting != nil {
                    finish(.failure(RemoteError("\(name) can't be reached.")))
                    connection.cancel()
                }
            }
        }
    }

    private func lost() {
        guard timers?.isCancelled == false else { return }
        timers?.cancel()
        connection.cancel()
        reportLost()
    }

    // MARK: Commands

    override func send(_ media: Media, at seconds: Double) async throws {
        guard let transport else { throw RemoteError("\(name) isn't ready.") }
        var content: [String: Any] = ["streamType": "BUFFERED"]
        switch media.source {
        case .stream(let url):
            content["contentId"] = url.absoluteString
            content["contentType"] = "application/x-mpegURL"
        case .file(let file):
            if let type = MediaServer.castType(of: file) {
                content["contentId"] = base + server.share(file, type: type)
                content["contentType"] = type
            } else {
                content["contentId"] = base + server.share(try await MediaServer.wav(of: file), type: "audio/wav")
                content["contentType"] = "audio/wav"
            }
        }
        if let song = media.song {
            var about: [String: Any] = ["metadataType": 3, "title": song.title, "artist": song.artist]
            if let album = song.albumName { about["albumName"] = album }
            if let art = song.artwork(800), art.scheme == "https" { about["images"] = [["url": art.absoluteString]] }
            content["metadata"] = about
        }
        staleSession = mediaSession ?? staleSession
        mediaSession = nil
        post(Channel.media, to: transport, ["type": "LOAD", "autoplay": true, "currentTime": seconds, "media": content])
    }

    override func sendPlay() async throws { command("PLAY") }
    override func sendPause() async throws { command("PAUSE") }
    override func sendSeek(_ seconds: Double) async throws { command("SEEK", ["currentTime": max(seconds, 0)]) }
    override func sendVolume(_ volume: Double) async throws {
        post(Channel.receiver, to: Self.receiver, ["type": "SET_VOLUME", "volume": ["level": volume]])
    }

    override func close() async {
        timers?.cancel()
        if let appSession {
            post(Channel.receiver, to: Self.receiver, ["type": "STOP", "sessionId": appSession])
            try? await Task.sleep(for: .milliseconds(300))
        }
        connection.cancel()
    }

    private func command(_ type: String, _ more: [String: Any] = [:]) {
        guard let transport, let mediaSession else { return }
        post(Channel.media, to: transport, more.merging(["type": type, "mediaSessionId": mediaSession]) { $1 })
    }

    // MARK: Reports

    private func handle(_ message: CastMessage) {
        heard = .now
        guard let body = try? JSONSerialization.jsonObject(with: Data(message.payload.utf8)) as? [String: Any],
              let type = body["type"] as? String else { return }
        switch (message.namespace, type) {
        case (Channel.heartbeat, "PING"):
            post(Channel.heartbeat, to: message.source, ["type": "PONG"])
        case (Channel.connection, "CLOSE"):
            if message.source == transport { lost() }
        case (Channel.receiver, "RECEIVER_STATUS"):
            guard let status = body["status"] as? [String: Any] else { return }
            if let level = (status["volume"] as? [String: Any])?["level"] as? Double { report(volume: level) }
            let apps = status["applications"] as? [[String: Any]] ?? []
            if let ours = apps.first(where: { $0["appId"] as? String == Self.app }) {
                appSession = ours["sessionId"] as? String
                transport = transport ?? ours["transportId"] as? String
            } else if transport != nil {
                // Someone else started casting to it.
                appSession = nil
                lost()
            }
        case (Channel.receiver, "LAUNCH_ERROR"):
            playbackLog.error("cast launch refused: \(message.payload, privacy: .public)")
        case (Channel.media, "MEDIA_STATUS"):
            (body["status"] as? [[String: Any]])?.first.map(handleMedia)
        case (Channel.media, "LOAD_FAILED"), (Channel.media, "LOAD_CANCELLED"), (Channel.media, "INVALID_REQUEST"):
            if type == "LOAD_FAILED" { reportFailure(RemoteError("\(name) couldn't play this song.")) }
        default: break
        }
    }

    private func handleMedia(_ status: [String: Any]) {
        guard let session = status["mediaSessionId"] as? Int, session != staleSession else { return }
        mediaSession = session
        let state = status["playerState"] as? String
        if state == "IDLE" {
            let reason = status["idleReason"] as? String
            guard reason == "FINISHED" || reason == "ERROR" else { return }
            mediaSession = nil
            staleSession = session
            if reason == "FINISHED" { reportEnded() } else { reportFailure(RemoteError("\(name) couldn't play this song.")) }
            return
        }
        report(playing: state == "PLAYING", buffering: state == "BUFFERING", at: status["currentTime"] as? Double ?? 0,
               duration: (status["media"] as? [String: Any])?["duration"] as? Double)
    }

    // MARK: Wire

    private func post(_ namespace: String, to destination: String, _ body: [String: Any]) {
        requestId += 1
        var body = body
        if namespace == Channel.receiver || namespace == Channel.media { body["requestId"] = requestId }
        guard let json = try? JSONSerialization.data(withJSONObject: body) else { return }
        let message = CastMessage(source: Self.sender, destination: destination, namespace: namespace,
                                  payload: String(decoding: json, as: UTF8.self)).encoded
        let length = withUnsafeBytes(of: UInt32(message.count).bigEndian) { Data($0) }
        connection.send(content: length + message, completion: .contentProcessed { _ in })
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard error == nil, let data, data.count == 4 else { return self.lost() }
                let length = data.reduce(0) { $0 << 8 | Int($1) }
                guard length > 0, length <= 1_048_576 else { return self.lost() }
                self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard error == nil, let data else { return self.lost() }
                        if let message = CastMessage(data) { self.handle(message) }
                        self.read()
                    }
                }
            }
        }
    }
}

/// The one protobuf message CastV2 uses, with a text payload.
struct CastMessage {
    var source = ""
    var destination = ""
    var namespace = ""
    var payload = ""

    init(source: String, destination: String, namespace: String, payload: String) {
        (self.source, self.destination, self.namespace, self.payload) = (source, destination, namespace, payload)
    }

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var at = 0
        func varint() -> Int? {
            var value = 0, shift = 0
            while at < bytes.count, shift < 35 {
                let byte = Int(bytes[at])
                at += 1
                value |= (byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while at < bytes.count {
            guard let tag = varint() else { return nil }
            switch tag & 7 {
            case 0: guard varint() != nil else { return nil }
            case 2:
                guard let length = varint(), at + length <= bytes.count else { return nil }
                let text = String(decoding: bytes[at..<(at + length)], as: UTF8.self)
                at += length
                switch tag >> 3 {
                case 2: source = text
                case 3: destination = text
                case 4: namespace = text
                case 6: payload = text
                default: break
                }
            default: return nil
            }
        }
    }

    var encoded: Data {
        var out = Data([0x08, 0x00])  // Protocol version 0.
        func field(_ tag: UInt8, _ text: String) {
            out.append(tag)
            var length = text.utf8.count
            while length > 0x7F {
                out.append(UInt8(length & 0x7F | 0x80))
                length >>= 7
            }
            out.append(UInt8(length))
            out.append(contentsOf: text.utf8)
        }
        field(0x12, source)
        field(0x1A, destination)
        field(0x22, namespace)
        out.append(contentsOf: [0x28, 0x00])  // The payload is text.
        field(0x32, payload)
        return out
    }
}
