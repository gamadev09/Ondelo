import Foundation

/// Plays on a UPnP / DLNA speaker: it's told by SOAP to fetch the song from
/// this Mac, as WAV so any of them can play it.
@MainActor
final class DlnaSession: RemoteSession {
    private static let transport = "urn:schemas-upnp-org:service:AVTransport:1"
    private static let rendering = "urn:schemas-upnp-org:service:RenderingControl:1"

    private let control: URL
    private let volumeControl: URL?
    private var base = ""
    private var polling: Task<Void, Never>?
    private var started = false

    init(name: String, control: URL, volumeControl: URL?) {
        self.control = control
        self.volumeControl = volumeControl
        super.init(name: name)
    }

    func connect() async throws {
        guard let host = control.host, let address = MediaServer.localAddress(reaching: host) else { throw RemoteError("\(name) can't be reached.") }
        _ = try await transport("GetTransportInfo")
        base = "http://\(address):\(try await server.start())"
        if let volumeControl,
           let answer = try? await soap(volumeControl, Self.rendering, "GetVolume", "<Channel>Master</Channel>"),
           let level = Xml.text("CurrentVolume", in: answer).flatMap(Double.init) { report(volume: min(level / 100, 1)) }
        polling = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                misses = await self.poll() ? 0 : misses + 1
                if misses == 5 { return self.reportLost() }
            }
        }
    }

    /// Asks how far along the speaker is. False when it doesn't answer.
    private func poll() async -> Bool {
        guard started else { return true }
        guard let state = try? await transport("GetTransportInfo"), let place = try? await transport("GetPositionInfo") else { return false }
        guard started else { return true }
        switch Xml.text("CurrentTransportState", in: state) ?? "" {
        case "STOPPED", "NO_MEDIA_PRESENT":
            started = false
            reportEnded()
        case let now:
            report(playing: now == "PLAYING", buffering: now == "TRANSITIONING",
                   at: Self.seconds(Xml.text("RelTime", in: place)) ?? position ?? 0,
                   duration: Self.seconds(Xml.text("TrackDuration", in: place)))
        }
        return true
    }

    // MARK: Commands

    override func send(_ media: Media, at seconds: Double) async throws {
        guard case .file(let file) = media.source else { throw RemoteError("This song can only be streamed, and \(name) needs a file.") }
        started = false
        let url = base + server.share(try await MediaServer.wav(of: file), type: "audio/wav")
        let about = Self.describe(url, song: media.song)
        _ = try await transport("SetAVTransportURI", "<CurrentURI>\(Xml.escape(url))</CurrentURI><CurrentURIMetaData>\(Xml.escape(about))</CurrentURIMetaData>")
        _ = try await transport("Play", "<Speed>1</Speed>")
        if seconds > 1 {
            // Most only accept a seek once they're playing.
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(200))
                if let state = try? await transport("GetTransportInfo"), Xml.text("CurrentTransportState", in: state) == "PLAYING" { break }
            }
            try? await sendSeek(seconds)
        }
        // Reports from before the song got going would look like its end.
        try await Task.sleep(for: .milliseconds(700))
        started = true
    }

    override func sendPlay() async throws { _ = try await transport("Play", "<Speed>1</Speed>") }
    override func sendPause() async throws { _ = try await transport("Pause") }
    override func sendSeek(_ seconds: Double) async throws {
        _ = try await transport("Seek", "<Unit>REL_TIME</Unit><Target>\(Self.clock(seconds))</Target>")
    }
    override func sendVolume(_ volume: Double) async throws {
        guard let volumeControl else { return }
        _ = try await soap(volumeControl, Self.rendering, "SetVolume",
                           "<Channel>Master</Channel><DesiredVolume>\(Int((volume * 100).rounded()))</DesiredVolume>")
    }

    override func stop() {
        started = false
        super.stop()
    }

    override func close() async {
        started = false
        polling?.cancel()
        _ = try? await transport("Stop")
    }

    // MARK: SOAP

    private func transport(_ action: String, _ arguments: String = "") async throws -> String {
        try await soap(control, Self.transport, action, arguments)
    }

    private func soap(_ url: URL, _ service: String, _ action: String, _ arguments: String) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(service)">\
        <InstanceID>0</InstanceID>\(arguments)</u:\(action)></s:Body></s:Envelope>
        """.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RemoteError("\(name) refused to \(action.lowercased()).") }
        return String(decoding: data, as: UTF8.self)
    }

    private static func describe(_ url: String, song: Song?) -> String {
        let art = song?.artwork(800).map { "<upnp:albumArtURI>\(Xml.escape($0.absoluteString))</upnp:albumArtURI>" } ?? ""
        let length = song?.durationSeconds.map { " duration=\"\(clock($0))\"" } ?? ""
        return """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1">\
        <dc:title>\(Xml.escape(song?.title ?? "Sonora"))</dc:title><upnp:artist>\(Xml.escape(song?.artist ?? ""))</upnp:artist>\
        <upnp:album>\(Xml.escape(song?.albumName ?? ""))</upnp:album><upnp:class>object.item.audioItem.musicTrack</upnp:class>\(art)\
        <res protocolInfo="http-get:*:audio/wav:DLNA.ORG_OP=01"\(length)>\(Xml.escape(url))</res></item></DIDL-Lite>
        """
    }

    private static func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    private static func seconds(_ clock: String?) -> Double? {
        let parts = clock?.split(separator: ":").map { Double($0) } ?? []
        guard parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        return h * 3600 + m * 60 + s
    }
}

/// The little XML that UPnP needs.
enum Xml {
    static func all(_ tag: String, in xml: String) -> [String] {
        let pattern = "<(?:\\w+:)?\(tag)(?:\\s[^>]*)?>([\\s\\S]*?)</(?:\\w+:)?\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            Range($0.range(at: 1), in: xml).map { String(xml[$0]) }
        }
    }

    static func text(_ tag: String, in xml: String) -> String? {
        guard let raw = all(tag, in: xml).first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")]
            .reduce(raw) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    static func escape(_ text: String) -> String {
        [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;"), ("'", "&apos;")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
