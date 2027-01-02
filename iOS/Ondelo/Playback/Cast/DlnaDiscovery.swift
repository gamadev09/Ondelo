import Darwin
import Foundation
import Observation

struct DlnaDevice: Identifiable, Hashable {
    let id: String // UDN
    let name: String
    let host: String
    let avControlURL: URL
    let rcControlURL: URL?
}

/// Discovers UPnP / DLNA MediaRenderer devices on the local Wi-Fi via SSDP
/// `M-SEARCH` UDP multicast. Gracefully no-ops if multicast permission is
/// unavailable on a physical device without Apple's multicast entitlement.
@Observable
@MainActor
final class DlnaDiscovery {
    private(set) var devices: [DlnaDevice] = []
    private var scanTask: Task<Void, Never>?
    private var fetchedLocations = Set<String>()
    private var devicesById: [String: DlnaDevice] = [:]

    func start() {
        guard scanTask == nil else { return }
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                let locations = await Self.probeSSDP()
                guard let self, !Task.isCancelled else { break }
                for location in locations where !self.fetchedLocations.contains(location) {
                    self.fetchedLocations.insert(location)
                    if let device = await Self.fetchDevice(location: location) {
                        self.devicesById[device.id] = device
                        self.devices = self.devicesById.values.sorted {
                            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stop(keepCache: Bool = true) {
        scanTask?.cancel()
        scanTask = nil
        if !keepCache {
            fetchedLocations.removeAll()
            devicesById.removeAll()
            devices = []
        }
    }

    nonisolated private static func probeSSDP() async -> Set<String> {
        await Task.detached(priority: .utility) {
            var locations = Set<String>()
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return locations }
            defer { close(fd) }

            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = DlnaProtocol.ssdpPort.bigEndian
            inet_pton(AF_INET, DlnaProtocol.ssdpAddress, &dest.sin_addr)

            for target in DlnaProtocol.searchTargets {
                let query = DlnaProtocol.buildSsdpQuery(searchTarget: target, mxSeconds: 2)
                query.withCString { ptr in
                    let len = strlen(ptr)
                    withUnsafePointer(to: &dest) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            _ = sendto(fd, ptr, len, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }

            let deadline = Date().addingTimeInterval(2.0)
            var buffer = [UInt8](repeating: 0, count: 4096)
            while Date() < deadline {
                let n = recv(fd, &buffer, buffer.count, 0)
                if n <= 0 { break }
                if let response = String(bytes: buffer[..<n], encoding: .utf8),
                   let location = DlnaProtocol.extractSsdpLocation(from: response) {
                    locations.insert(location)
                }
            }
            return locations
        }.value
    }

    nonisolated private static func fetchDevice(location: String) async -> DlnaDevice? {
        guard let url = URL(string: location),
              let host = url.host,
              LocalMediaServer.isPrivateIPv4(host) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 2.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let xml = String(data: data, encoding: .utf8),
              let parsed = DlnaProtocol.parseRemoteDescription(xml: xml),
              let avURL = DlnaProtocol.resolveTrustedControlURL(raw: parsed.avControl, locationURL: url, expectedHost: host) else {
            return nil
        }
        let rcURL = parsed.rcControl.flatMap {
            DlnaProtocol.resolveTrustedControlURL(raw: $0, locationURL: url, expectedHost: host)
        }
        return DlnaDevice(
            id: parsed.udn ?? "\(host):\(parsed.friendlyName)",
            name: parsed.friendlyName,
            host: host,
            avControlURL: avURL,
            rcControlURL: rcURL
        )
    }
}
