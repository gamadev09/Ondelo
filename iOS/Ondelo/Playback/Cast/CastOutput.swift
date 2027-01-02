import Foundation
import Network
import Security

/// Pure Swift Google Cast V2 `RemoteOutput` talking directly to a receiver
/// over TLS (`NWConnection`) using length-prefixed protobuf `CastMessage` frames.
@MainActor
final class CastOutput: RemoteOutput {
    let device: CastDevice
    var name: String { device.name }
    private(set) var isPlaying = false
    private(set) var duration: Double?
    private(set) var volume: Double?

    var position: Double? {
        guard let base = reportedPosition else { return nil }
        if isPlaying, let anchor = reportedAt {
            let elapsed = max(0, Date().timeIntervalSince(anchor))
            let interpolated = base + elapsed
            if let duration { return min(duration, interpolated) }
            return interpolated
        }
        return base
    }

    var onChange: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailed: ((Error) -> Void)?
    var onLost: (() -> Void)?

    private let senderId = "sender-0"
    private let receiverId = "receiver-0"
    private let queue = DispatchQueue(label: "com.music.gamadev09.ondelo.cast", qos: .userInitiated)

    private var connection: NWConnection?
    private var heartbeatTimer: Timer?
    private var receiveBuffer = Data()
    private var requestId = 1

    private var transportId: String?
    private var sessionId: String?
    private var mediaSessionId: Int?
    private var launchRequested = false
    private var disconnected = false

    private var reportedPosition: Double?
    private var reportedAt: Date?
    private var pendingLoad: (source: AudioEngine.Source, song: Song?, at: Double, autoplay: Bool)?
    private var wantsAutoplay = false

    init(device: CastDevice) {
        self.device = device
    }

    func connect() {
        guard connection == nil, !disconnected else { return }

        let tls = NWProtocolTLS.Options()
        // Chromecasts use self-signed device certificates on the local LAN.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in
            complete(true)
        }, queue)
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let conn = NWConnection(to: device.endpoint, using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                self?.handleState(state)
            }
        }
        conn.start(queue: queue)
    }

    private func handleState(_ state: NWConnection.State) {
        guard !disconnected else { return }
        switch state {
        case .ready:
            startReceiving()
            sendJSON(destination: receiverId, namespace: CastNamespace.connection, payload: ["type": "CONNECT"])
            sendJSON(destination: receiverId, namespace: CastNamespace.receiver, payload: ["type": "GET_STATUS", "requestId": nextId()])
            startHeartbeat()
        case .failed(let error):
            guard !disconnected else { return }
            disconnected = true
            cleanupTimers()
            onFailed?(error)
            onLost?()
        case .cancelled:
            if !disconnected {
                disconnected = true
                cleanupTimers()
                onLost?()
            }
        default:
            break
        }
    }

    // MARK: - RemoteOutput

    func load(_ source: AudioEngine.Source, song: Song?, at seconds: Double) {
        pendingLoad = (source, song, seconds, wantsAutoplay)
        reportedPosition = seconds
        reportedAt = Date()
        duration = song?.durationSeconds
        if transportId != nil {
            flushPendingLoad()
        } else if connection == nil {
            connect()
        }
    }

    func play() {
        wantsAutoplay = true
        if let pending = pendingLoad {
            pendingLoad = (pending.source, pending.song, pending.at, true)
        }
        guard let transportId, let mediaSessionId else { return }
        sendJSON(destination: transportId, namespace: CastNamespace.media, payload: [
            "type": "PLAY",
            "mediaSessionId": mediaSessionId,
            "requestId": nextId(),
        ])
    }

    func pause() {
        wantsAutoplay = false
        if let pending = pendingLoad {
            pendingLoad = (pending.source, pending.song, pending.at, false)
        }
        guard let transportId, let mediaSessionId else { return }
        sendJSON(destination: transportId, namespace: CastNamespace.media, payload: [
            "type": "PAUSE",
            "mediaSessionId": mediaSessionId,
            "requestId": nextId(),
        ])
    }

    func seek(to seconds: Double) {
        reportedPosition = seconds
        reportedAt = Date()
        guard let transportId, let mediaSessionId else {
            if let pending = pendingLoad {
                pendingLoad = (pending.source, pending.song, seconds, pending.autoplay)
            }
            return
        }
        sendJSON(destination: transportId, namespace: CastNamespace.media, payload: [
            "type": "SEEK",
            "mediaSessionId": mediaSessionId,
            "currentTime": max(0, seconds),
            "requestId": nextId(),
        ])
    }

    func stop() {
        isPlaying = false
        guard let transportId, let mediaSessionId else { return }
        sendJSON(destination: transportId, namespace: CastNamespace.media, payload: [
            "type": "STOP",
            "mediaSessionId": mediaSessionId,
            "requestId": nextId(),
        ])
    }

    func setVolume(_ level: Double) {
        let clamped = max(0, min(1, level))
        volume = clamped
        sendJSON(destination: receiverId, namespace: CastNamespace.receiver, payload: [
            "type": "SET_VOLUME",
            "volume": ["level": clamped, "muted": false],
            "requestId": nextId(),
        ])
    }

    func disconnect() {
        guard !disconnected else { return }
        disconnected = true
        cleanupTimers()
        if let sessionId {
            sendJSON(destination: receiverId, namespace: CastNamespace.receiver, payload: [
                "type": "STOP",
                "sessionId": sessionId,
                "requestId": nextId(),
            ])
        }
        connection?.cancel()
        connection = nil
        transportId = nil
        sessionId = nil
        mediaSessionId = nil
        isPlaying = false
        LocalMediaServer.shared.stop()
    }

    // MARK: - Media loading

    private func flushPendingLoad() {
        guard let transportId, let pending = pendingLoad else { return }
        pendingLoad = nil

        Task { @MainActor in
            let contentId: String
            let contentType: String

            switch pending.source {
            case .file(let fileURL):
                contentType = LocalMediaServer.mimeType(for: fileURL)
                guard let hosted = await LocalMediaServer.shared.serve(fileURL: fileURL, mimeType: contentType) else {
                    onFailed?(NSError(domain: "CastOutput", code: -1, userInfo: [NSLocalizedDescriptionKey: "Couldn't serve audio file on local Wi-Fi."]))
                    return
                }
                contentId = hosted.absoluteString
            case .stream(let streamURL):
                guard streamURL.scheme == "http" || streamURL.scheme == "https" else {
                    onFailed?(NSError(domain: "CastOutput", code: -2, userInfo: [NSLocalizedDescriptionKey: "This stream can't be sent to Chromecast."]))
                    return
                }
                contentId = streamURL.absoluteString
                contentType = streamURL.pathExtension.lowercased() == "m3u8" ? "application/x-mpegurl" : "audio/mp4"
            }

            var metadata: [String: Any] = [
                "metadataType": 3, // MUSIC_TRACK
                "title": pending.song?.title ?? "Ondelo",
                "artist": pending.song?.artist ?? "",
            ]
            if let album = pending.song?.albumName {
                metadata["albumName"] = album
            }
            if let artURL = pending.song?.artwork(544)?.absoluteString {
                metadata["images"] = [["url": artURL]]
            }

            var media: [String: Any] = [
                "contentId": contentId,
                "contentType": contentType,
                "streamType": "BUFFERED",
                "metadata": metadata,
            ]
            if let dur = pending.song?.durationSeconds, dur > 0 {
                media["duration"] = dur
            }

            sendJSON(destination: transportId, namespace: CastNamespace.media, payload: [
                "type": "LOAD",
                "requestId": nextId(),
                "media": media,
                "autoplay": pending.autoplay,
                "currentTime": max(0, pending.at),
            ])
        }
    }

    // MARK: - Receiving & Parsing

    private func startReceiving() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, !self.disconnected else { return }
                if let data, !data.isEmpty {
                    self.receiveBuffer.append(data)
                    self.drainFrames()
                }
                if isComplete || error != nil {
                    self.disconnected = true
                    self.cleanupTimers()
                    self.onLost?()
                    return
                }
                self.startReceiving()
            }
        }
    }

    private func drainFrames() {
        while receiveBuffer.count >= 4 {
            let start = receiveBuffer.startIndex
            let length = receiveBuffer[start..<(start + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            // Reject corrupt frames (> 1 MB) to avoid runaway allocation.
            guard length > 0 && length <= 1_048_576 else {
                receiveBuffer.removeAll(keepingCapacity: false)
                break
            }
            let total = 4 + Int(length)
            guard receiveBuffer.count >= total else { break }
            let body = Data(receiveBuffer[(start + 4)..<(start + total)])
            receiveBuffer.removeFirst(total)
            if receiveBuffer.isEmpty {
                receiveBuffer = Data()
            }
            if let message = CastMessage.decode(body) {
                handleMessage(message)
            }
        }
    }

    private func handleMessage(_ message: CastMessage) {
        guard let text = message.payloadUtf8,
              let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String else { return }

        switch message.namespace {
        case CastNamespace.heartbeat:
            if type == "PING" {
                sendJSON(destination: message.sourceId, namespace: CastNamespace.heartbeat, payload: ["type": "PONG"])
            }
        case CastNamespace.receiver:
            if type == "RECEIVER_STATUS", let status = json["status"] as? [String: Any] {
                handleReceiverStatus(status)
            }
        case CastNamespace.media:
            if type == "MEDIA_STATUS", let statuses = json["status"] as? [[String: Any]], let first = statuses.first {
                handleMediaStatus(first)
            }
        default:
            break
        }
    }

    private func handleReceiverStatus(_ status: [String: Any]) {
        if let vol = status["volume"] as? [String: Any], let level = vol["level"] as? Double {
            volume = max(0, min(1, level))
            onChange?()
        }

        let apps = status["applications"] as? [[String: Any]] ?? []
        if let app = apps.first(where: { ($0["appId"] as? String) == CastNamespace.defaultMediaReceiverAppId }),
           let tid = app["transportId"] as? String {
            sessionId = app["sessionId"] as? String
            if transportId != tid {
                transportId = tid
                sendJSON(destination: tid, namespace: CastNamespace.connection, payload: ["type": "CONNECT"])
                flushPendingLoad()
            }
        } else if !launchRequested {
            launchRequested = true
            sendJSON(destination: receiverId, namespace: CastNamespace.receiver, payload: [
                "type": "LAUNCH",
                "appId": CastNamespace.defaultMediaReceiverAppId,
                "requestId": nextId(),
            ])
        }
    }

    private func handleMediaStatus(_ status: [String: Any]) {
        if let msid = status["mediaSessionId"] as? Int {
            mediaSessionId = msid
        }
        if let currentTime = status["currentTime"] as? Double {
            reportedPosition = currentTime
            reportedAt = Date()
        }
        if let media = status["media"] as? [String: Any], let dur = media["duration"] as? Double, dur > 0 {
            duration = dur
        }
        let playerState = (status["playerState"] as? String)?.uppercased() ?? ""
        let idleReason = (status["idleReason"] as? String)?.uppercased() ?? ""

        let wasPlaying = isPlaying
        isPlaying = playerState == "PLAYING" || playerState == "BUFFERING"
        if playerState == "IDLE" && idleReason == "FINISHED" {
            isPlaying = false
            onEnded?()
        } else if wasPlaying != isPlaying || reportedPosition != nil {
            onChange?()
        }
    }

    // MARK: - Sending & Heartbeat

    private func sendJSON(destination: String, namespace: String, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: data, encoding: .utf8) else { return }
        let msg = CastMessage(
            sourceId: senderId,
            destinationId: destination,
            namespace: namespace,
            payloadUtf8: jsonString
        )
        connection?.send(content: msg.framed(), completion: .contentProcessed { _ in })
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.disconnected else { return }
                self.sendJSON(destination: self.receiverId, namespace: CastNamespace.heartbeat, payload: ["type": "PING"])
            }
        }
    }

    private func cleanupTimers() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func nextId() -> Int {
        defer { requestId += 1 }
        return requestId
    }
}
