import Darwin
import Foundation
import Network
import Observation

/// Discovers Ondelo TV receivers on the local Wi-Fi (via Bonjour
/// `_sonora-remote._tcp` and UDP LAN broadcast `SONORA_DISCOVER` on port 8766)
/// and controls playback over HTTP — matching Android `TvRemoteController.kt`.
@Observable
@MainActor
final class TvRemoteController {
    static let shared = TvRemoteController()

    nonisolated private static let discoveryUDPPort: UInt16 = 8766
    nonisolated private static let discoveryProbe = "SONORA_DISCOVER"
    private static let pollIntervalNs: UInt64 = 1_500_000_000

    struct TvDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let host: String
        let port: Int
    }

    struct TvStatus: Equatable {
        var isPlaying = false
        var title = "Nothing playing"
        var artist = "Ondelo"
        var artworkUrl: String?
        var currentPositionMs: Int64 = 0
        var durationMs: Int64 = 0
        var volumePercent = 50
    }

    private(set) var devices: [TvDevice] = []
    private(set) var connectedDevice: TvDevice?
    private(set) var status: TvStatus?
    private(set) var error: String?

    var isConnected: Bool { connectedDevice != nil }

    private var browser: NWBrowser?
    private var udpTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var devicesById: [String: TvDevice] = [:]

    private init() {}

    func startDiscovery() {
        if udpTask == nil {
            udpTask = Task { [weak self] in
                while !Task.isCancelled {
                    let found = await Self.probeLanUDP()
                    guard let self, !Task.isCancelled else { break }
                    for item in found {
                        self.register(rawName: item.name, host: item.host, port: item.port)
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
        }

        if browser == nil {
            let newBrowser = NWBrowser(for: .bonjour(type: "_sonora-remote._tcp", domain: nil), using: .tcp)
            newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    self?.resolveResults(results)
                }
            }
            browser = newBrowser
            newBrowser.start(queue: .main)
        }
    }

    func stopDiscovery(keepCache: Bool = true) {
        udpTask?.cancel()
        udpTask = nil
        browser?.cancel()
        browser = nil
        if !keepCache {
            devicesById.removeAll()
            devices = []
        }
    }

    func connect(_ device: TvDevice) {
        connectedDevice = device
        error = nil
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                if let fetched = await Self.fetchStatus(device: device) {
                    self.status = fetched
                    self.error = nil
                } else {
                    self.error = "Unable to reach \(device.name)"
                }
                try? await Task.sleep(nanoseconds: Self.pollIntervalNs)
            }
        }
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        connectedDevice = nil
        status = nil
        error = nil
    }

    func playPause() { sendAction("play_pause") }
    func next() { sendAction("next") }
    func previous() { sendAction("previous") }

    func seek(ms: Int64) {
        sendAction("seek", extra: ["ms": String(max(0, ms))])
    }

    func setVolume(percent: Int) {
        let clamped = max(0, min(100, percent))
        if status != nil { status?.volumePercent = clamped }
        sendAction("volume", extra: ["level": String(clamped)])
    }

    func playSong(_ song: Song) {
        guard let device = connectedDevice, !song.videoId.isEmpty else { return }
        var items: [String: String] = [
            "videoId": song.videoId,
            "title": song.title.isEmpty ? "Track" : song.title,
            "artist": song.artist,
        ]
        if let thumb = song.thumbnailUrl, !thumb.isEmpty {
            items["thumbnailUrl"] = thumb
        }
        let body = formEncode(items)
        Task {
            await Self.postForm(urlString: "http://\(device.host):\(device.port)/api/play", body: body)
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let refreshed = await Self.fetchStatus(device: device) {
                self.status = refreshed
                self.error = nil
            }
        }
    }

    // MARK: - Private

    private func sendAction(_ action: String, extra: [String: String] = [:]) {
        guard let device = connectedDevice else { return }
        var params = extra
        params["action"] = action
        let body = formEncode(params)
        Task {
            await Self.postForm(urlString: "http://\(device.host):\(device.port)/api/action", body: body)
            if let refreshed = await Self.fetchStatus(device: device) {
                self.status = refreshed
                self.error = nil
            }
        }
    }

    private func formEncode(_ params: [String: String]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._*"))
        return params.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    private func register(rawName: String, host: String, port: Int) {
        guard LocalMediaServer.isPrivateIPv4(host), (1...65535).contains(port) else { return }
        let cleanName = rawName
            .replacingOccurrences(of: "Sonora TV", with: "Ondelo TV")
            .replacingOccurrences(of: "Sonora", with: "Ondelo")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleanName.isEmpty ? "Ondelo TV" : cleanName
        let device = TvDevice(id: "\(host):\(port)", name: name, host: host, port: port)
        devicesById[device.id] = device
        devices = devicesById.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func resolveResults(_ results: Set<NWBrowser.Result>) {
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            let conn = NWConnection(to: result.endpoint, using: .tcp)
            conn.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    if case .hostPort(let host, let port)? = conn.currentPath?.remoteEndpoint {
                        let ip = "\(host)".components(separatedBy: "%").first ?? "\(host)"
                        let portNum = Int(port.rawValue)
                        Task { @MainActor in
                            self?.register(rawName: name, host: ip, port: portNum)
                        }
                    }
                    conn.cancel()
                } else if case .failed = state {
                    conn.cancel()
                }
            }
            conn.start(queue: .global(qos: .utility))
        }
    }

    nonisolated private static func probeLanUDP() async -> [(name: String, host: String, port: Int)] {
        await Task.detached(priority: .utility) {
            var found: [(String, String, Int)] = []
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return found }
            defer { close(fd) }

            var broadcast: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 1, tv_usec: 200_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            var targets = ["255.255.255.255"]
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            if getifaddrs(&ifaddr) == 0, let first = ifaddr {
                var ptr: UnsafeMutablePointer<ifaddrs>? = first
                while let curr = ptr {
                    let iface = curr.pointee
                    let flags = Int32(iface.ifa_flags)
                    if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                       let bcast = iface.ifa_dstaddr, bcast.pointee.sa_family == UInt8(AF_INET) {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(bcast, socklen_t(bcast.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            targets.append(String(cString: host))
                        }
                    }
                    ptr = iface.ifa_next
                }
                freeifaddrs(ifaddr)
            }

            let probeData = Array(discoveryProbe.utf8)
            for ip in Set(targets) {
                var dest = sockaddr_in()
                dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dest.sin_family = sa_family_t(AF_INET)
                dest.sin_port = discoveryUDPPort.bigEndian
                inet_pton(AF_INET, ip, &dest.sin_addr)
                _ = probeData.withUnsafeBytes { buf in
                    withUnsafePointer(to: &dest) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }

            let deadline = Date().addingTimeInterval(1.2)
            var buf = [UInt8](repeating: 0, count: 512)
            while Date() < deadline {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                    }
                }
                if n <= 0 { break }
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard inet_ntop(AF_INET, &sender.sin_addr, &hostBuf, socklen_t(hostBuf.count)) != nil else { continue }
                let host = String(cString: hostBuf)
                if let json = (try? JSONSerialization.jsonObject(with: Data(buf[..<n]))) as? [String: Any] {
                    let port = (json["port"] as? Int) ?? 8765
                    let name = (json["name"] as? String) ?? "Ondelo TV"
                    found.append((name, host, port))
                }
            }
            return found
        }.value
    }

    nonisolated private static func postForm(urlString: String, body: String) async {
        guard let url = URL(string: urlString) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.5
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        _ = try? await URLSession.shared.data(for: req)
    }

    nonisolated private static func fetchStatus(device: TvDevice) async -> TvStatus? {
        guard let url = URL(string: "http://\(device.host):\(device.port)/api/status") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return TvStatus(
            isPlaying: (json["isPlaying"] as? Bool) ?? false,
            title: ((json["title"] as? String)?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                ? (json["title"] as! String) : "Nothing playing",
            artist: (json["artist"] as? String) ?? "Ondelo",
            artworkUrl: (json["artworkUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            currentPositionMs: (json["currentPositionMs"] as? NSNumber)?.int64Value ?? 0,
            durationMs: (json["durationMs"] as? NSNumber)?.int64Value ?? 0,
            volumePercent: max(0, min(100, (json["volumePercent"] as? Int) ?? 50))
        )
    }
}
