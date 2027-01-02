import Foundation

/// UPnP / DLNA MediaRenderer `RemoteOutput` controlled over LAN HTTP SOAP.
@MainActor
final class DlnaOutput: RemoteOutput {
    let device: DlnaDevice
    var name: String { device.name }
    private(set) var isPlaying = false
    private(set) var position: Double?
    private(set) var duration: Double?
    private(set) var volume: Double?

    var onChange: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailed: ((Error) -> Void)?
    var onLost: (() -> Void)?

    private var pollTask: Task<Void, Never>?
    private var volumeTask: Task<Void, Never>?
    private var disconnected = false
    private var hadStartedPlaying = false

    init(device: DlnaDevice) {
        self.device = device
        Task { await refreshVolume() }
    }

    // MARK: - RemoteOutput

    func load(_ source: AudioEngine.Source, song: Song?, at seconds: Double) {
        hadStartedPlaying = false
        position = seconds
        duration = song?.durationSeconds

        Task { @MainActor in
            let streamURL: String
            let mimeType: String
            switch source {
            case .file(let fileURL):
                mimeType = LocalMediaServer.mimeType(for: fileURL)
                guard let hosted = await LocalMediaServer.shared.serve(fileURL: fileURL, mimeType: mimeType) else {
                    onFailed?(NSError(domain: "DlnaOutput", code: -1, userInfo: [NSLocalizedDescriptionKey: "Couldn't serve audio file on local Wi-Fi."]))
                    return
                }
                streamURL = hosted.absoluteString
            case .stream(let url):
                guard url.scheme == "http" || url.scheme == "https" else {
                    onFailed?(NSError(domain: "DlnaOutput", code: -2, userInfo: [NSLocalizedDescriptionKey: "This stream can't be sent to DLNA."]))
                    return
                }
                streamURL = url.absoluteString
                mimeType = "audio/mp4"
            }

            let artworkURL = song?.artwork(544)?.absoluteString
            let envelope = DlnaProtocol.setAVTransportURIEnvelope(
                streamURL: streamURL,
                mimeType: mimeType,
                song: song,
                artworkURL: artworkURL
            )
            let ok = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                                    action: "SetAVTransportURI", body: envelope)
            guard ok else {
                onFailed?(NSError(domain: "DlnaOutput", code: -3, userInfo: [NSLocalizedDescriptionKey: "Couldn't send song to \(device.name)."]))
                return
            }
            if seconds > 1 {
                _ = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                                   action: "Seek", body: DlnaProtocol.seekEnvelope(seconds: seconds))
            }
            startPolling()
        }
    }

    func play() {
        isPlaying = true
        onChange?()
        Task {
            _ = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                               action: "Play", body: DlnaProtocol.playEnvelope())
            startPolling()
        }
    }

    func pause() {
        isPlaying = false
        onChange?()
        Task {
            _ = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                               action: "Pause", body: DlnaProtocol.pauseEnvelope())
        }
    }

    func seek(to seconds: Double) {
        position = seconds
        onChange?()
        Task {
            _ = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                               action: "Seek", body: DlnaProtocol.seekEnvelope(seconds: seconds))
        }
    }

    func stop() {
        isPlaying = false
        hadStartedPlaying = false
        Task {
            _ = await postSOAP(url: device.avControlURL, service: DlnaProtocol.serviceAVTransport,
                               action: "Stop", body: DlnaProtocol.stopEnvelope())
        }
    }

    func setVolume(_ level: Double) {
        guard let rcURL = device.rcControlURL else { return }
        let clamped = max(0, min(1, level))
        volume = clamped
        volumeTask?.cancel()
        volumeTask = Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            _ = await postSOAP(url: rcURL, service: DlnaProtocol.serviceRenderingControl,
                               action: "SetVolume", body: DlnaProtocol.setVolumeEnvelope(percent: Int((clamped * 100).rounded())))
        }
    }

    func disconnect() {
        guard !disconnected else { return }
        disconnected = true
        pollTask?.cancel()
        pollTask = nil
        volumeTask?.cancel()
        volumeTask = nil
        isPlaying = false
        let avURL = device.avControlURL
        Task {
            _ = await Self.sendSOAP(url: avURL, service: DlnaProtocol.serviceAVTransport,
                                    action: "Stop", body: DlnaProtocol.stopEnvelope())
        }
        LocalMediaServer.shared.stop()
    }

    // MARK: - Polling & SOAP

    private func startPolling() {
        guard pollTask == nil, !disconnected else { return }
        pollTask = Task { [weak self] in
            var failures = 0
            while let self, !Task.isCancelled, !self.disconnected {
                let transport = await self.postSOAPResponse(
                    url: self.device.avControlURL,
                    service: DlnaProtocol.serviceAVTransport,
                    action: "GetTransportInfo",
                    body: DlnaProtocol.getTransportInfoEnvelope()
                )
                guard let transport else {
                    failures += 1
                    if failures >= 5 {
                        self.disconnected = true
                        self.onLost?()
                        break
                    }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                failures = 0

                if let state = DlnaProtocol.parseTransportState(xml: transport) {
                    if state == "PLAYING" || state == "TRANSITIONING" {
                        self.hadStartedPlaying = true
                        self.isPlaying = true
                    } else if state == "PAUSED_PLAYBACK" {
                        self.isPlaying = false
                    } else if state == "STOPPED" {
                        let ended = self.hadStartedPlaying
                        self.hadStartedPlaying = false
                        self.isPlaying = false
                        if ended {
                            self.onEnded?()
                        }
                    }
                }

                if let posXML = await self.postSOAPResponse(
                    url: self.device.avControlURL,
                    service: DlnaProtocol.serviceAVTransport,
                    action: "GetPositionInfo",
                    body: DlnaProtocol.getPositionInfoEnvelope()
                ) {
                    let info = DlnaProtocol.parsePositionInfo(xml: posXML)
                    if let p = info.position { self.position = p }
                    if let d = info.duration, d > 0 { self.duration = d }
                }

                self.onChange?()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }

    private func refreshVolume() async {
        guard let rcURL = device.rcControlURL,
              let xml = await postSOAPResponse(url: rcURL, service: DlnaProtocol.serviceRenderingControl,
                                               action: "GetVolume", body: DlnaProtocol.getVolumeEnvelope()),
              let level = DlnaProtocol.parseVolume(xml: xml) else { return }
        volume = level
        onChange?()
    }

    private func postSOAP(url: URL, service: String, action: String, body: String) async -> Bool {
        await Self.sendSOAP(url: url, service: service, action: action, body: body) != nil
    }

    private func postSOAPResponse(url: URL, service: String, action: String, body: String) async -> String? {
        await Self.sendSOAP(url: url, service: service, action: action, body: body)
    }

    nonisolated private static func sendSOAP(url: URL, service: String, action: String, body: String) async -> String? {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.5
        req.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = Data(body.utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
