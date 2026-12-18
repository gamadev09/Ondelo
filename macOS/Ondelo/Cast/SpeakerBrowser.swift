import Foundation
import Network
import Observation

struct NetworkSpeaker: Identifiable, Hashable {
    enum Kind: Hashable {
        case cast(NWEndpoint)
        case dlna(control: URL, volume: URL?)
    }

    var id: String
    var name: String
    var kind: Kind

    var kindName: String { if case .cast = kind { "Chromecast" } else { "DLNA" } }
}

/// Finds Chromecasts (Bonjour) and DLNA speakers (SSDP). It only looks while
/// the output list is open, since macOS asks permission the first time.
@MainActor
@Observable
final class SpeakerBrowser {
    static let shared = SpeakerBrowser()

    private(set) var speakers: [NetworkSpeaker] = []
    private(set) var connecting: String?
    private(set) var connected: String?
    private(set) var error: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private weak var session: RemoteSession?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var casts: [NetworkSpeaker] = []
    @ObservationIgnored private var renderers: [String: NetworkSpeaker] = [:]

    // MARK: Looking

    func start() {
        error = nil
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                self?.casts = results.compactMap { result in
                    guard case .service(let service, _, _, _) = result.endpoint else { return nil }
                    var txt: NWTXTRecord?
                    if case .bonjour(let record) = result.metadata { txt = record }
                    return NetworkSpeaker(id: txt?["id"] ?? service, name: txt?["fn"] ?? service, kind: .cast(result.endpoint))
                }
                self?.merge()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
        search = Task { [weak self] in
            while !Task.isCancelled {
                let found = await Task.detached { await Ssdp.search() }.value
                guard let self, !Task.isCancelled else { return }
                for speaker in found { self.renderers[speaker.id] = speaker }
                self.merge()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        browser?.cancel()
        browser = nil
        search?.cancel()
        search = nil
    }

    private func merge() {
        speakers = (casts + renderers.values).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Connecting

    func connect(to speaker: NetworkSpeaker) {
        guard connecting == nil, connected != speaker.id else { return }
        connecting = speaker.id
        error = nil
        Task {
            defer { connecting = nil }
            let session: RemoteSession
            do {
                switch speaker.kind {
                case .cast(let endpoint):
                    let cast = CastSession(name: speaker.name, endpoint: endpoint)
                    session = cast
                    do { try await cast.connect() } catch { cast.disconnect(); throw error }
                case .dlna(let control, let volume):
                    let dlna = DlnaSession(name: speaker.name, control: control, volumeControl: volume)
                    session = dlna
                    do { try await dlna.connect() } catch { dlna.disconnect(); throw error }
                }
            } catch {
                self.error = error.localizedDescription
                return
            }
            PlayerController.shared.setRemote(session)
            self.session = session
            connected = speaker.id
        }
    }

    func disconnect() {
        guard connected != nil else { return }
        connected = nil
        PlayerController.shared.setRemote(nil)
    }

    /// A speaker keeps playing what it was given, so it's told to stop before Sonora quits.
    var isConnected: Bool { session != nil && connected != nil }
    func stopForQuit() async { await session?.close() }

    /// The speaker dropped out by itself.
    func forgetConnection() { connected = nil }
}

/// UPnP discovery: one multicast question, then each answer's description.
enum Ssdp {
    static func search() async -> [NetworkSpeaker] {
        var found: [NetworkSpeaker] = []
        for (location, host) in answers() {
            // Only fetch from the device that answered, never an address it names elsewhere.
            guard location.host == host,
                  let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: location, timeoutInterval: 3)),
                  let speaker = speaker(String(decoding: data, as: UTF8.self), at: location) else { continue }
            found.append(speaker)
        }
        return found
    }

    static func speaker(_ xml: String, at location: URL) -> NetworkSpeaker? {
        let services = Xml.all("service", in: xml)
        func control(_ kind: String) -> URL? {
            services.first { Xml.text("serviceType", in: $0)?.contains(":service:\(kind):") == true }
                .flatMap { Xml.text("controlURL", in: $0) }
                .flatMap { URL(string: $0, relativeTo: location)?.absoluteURL }
                .flatMap { $0.host == location.host ? $0 : nil }
        }
        guard let name = Xml.text("friendlyName", in: xml), let transport = control("AVTransport") else { return nil }
        return NetworkSpeaker(id: Xml.text("UDN", in: xml) ?? location.absoluteString, name: name,
                              kind: .dlna(control: transport, volume: control("RenderingControl")))
    }

    private static func answers() -> [URL: String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [:] }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var group = sockaddr_in()
        group.sin_family = sa_family_t(AF_INET)
        group.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &group.sin_addr)
        let question = Data(("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\n"
            + "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n").utf8)
        for _ in 0..<2 {
            _ = question.withUnsafeBytes { bytes in
                withUnsafePointer(to: &group) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        var found: [URL: String] = [:]
        let until = Date().addingTimeInterval(3)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < until {
            var from = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &size) }
            }
            guard count > 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            let line = String(decoding: buffer[0..<count], as: UTF8.self).components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("location:") }
            if let url = line.flatMap({ URL(string: $0.dropFirst(9).trimmingCharacters(in: .whitespaces)) }) { found[url] = String(cString: text) }
        }
        return found
    }
}
