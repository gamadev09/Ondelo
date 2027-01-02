import Darwin
import Foundation
import Network

/// Lightweight local LAN HTTP/1.1 server for serving active local/downloaded
/// audio files (with HTTP 206 Range support for seeking) and artwork to
/// Chromecast and DLNA receivers on the same Wi-Fi network.
@MainActor
final class LocalMediaServer {
    static let shared = LocalMediaServer()

    private let queue = DispatchQueue(label: "com.music.gamadev09.ondelo.mediaserver", qos: .userInitiated)
    private var listener: NWListener?
    private(set) var port: UInt16 = 0

    private let store = MediaStore()

    private init() {}

    /// Starts listening on an ephemeral TCP port. Idempotent if already running.
    func start() async throws -> UInt16 {
        if let listener, listener.state == .ready, port > 0 { return port }
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let newListener = try NWListener(using: params, on: .any)
        self.listener = newListener

        let store = self.store
        let queue = self.queue
        newListener.newConnectionHandler = { conn in
            Self.handleConnection(conn, store: store, queue: queue)
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce()
            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() {
                        continuation.resume(returning: newListener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if once.claim() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if once.claim() {
                        continuation.resume(throwing: URLError(.cancelled))
                    }
                default:
                    break
                }
            }
            newListener.start(queue: queue)
        }

        self.port = boundPort
        return boundPort
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        store.clear()
    }

    /// Registers a local audio file and returns its LAN HTTP URL.
    func serve(fileURL: URL, mimeType: String? = nil) async -> URL? {
        guard let port = try? await start(), port > 0, let ip = Self.localIPv4Address() else { return nil }
        let ext = fileURL.pathExtension.isEmpty ? "m4a" : fileURL.pathExtension.lowercased()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
        let path = "/track/\(token).\(ext)"
        let resolvedMime = mimeType ?? Self.mimeType(for: fileURL)
        store.setTrack(path: path, fileURL: fileURL, mimeType: resolvedMime)
        return URL(string: "http://\(ip):\(port)\(path)")
    }

    /// Registers artwork bytes and returns its LAN HTTP URL.
    func serveArtwork(data: Data) async -> URL? {
        guard !data.isEmpty, let port = try? await start(), port > 0, let ip = Self.localIPv4Address() else { return nil }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        let path = "/artwork/\(token).jpg"
        store.setArtwork(path: path, data: data)
        return URL(string: "http://\(ip):\(port)\(path)")
    }

    /// Downloads artwork from a remote URL and hosts it on the local server for DLNA renderers.
    func serveArtwork(from remoteURL: URL?) async -> URL? {
        guard let remoteURL else { return nil }
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 4
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty else { return nil }
        return await serveArtwork(data: data)
    }

    static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "ogg", "opus": return "audio/ogg"
        case "webm": return "audio/webm"
        case "aac": return "audio/aac"
        case "m4a", "mp4", "alac": return "audio/mp4"
        default: return "audio/mp4"
        }
    }

    /// Returns the device's private LAN IPv4 address (preferring Wi-Fi `en0`).
    nonisolated static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(name: String, ip: String)] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let addr = current.pointee
            let flags = Int32(addr.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let sa = addr.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    if isPrivateIPv4(ip) {
                        let name = String(cString: current.pointee.ifa_name)
                        candidates.append((name, ip))
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        if let en0 = candidates.first(where: { $0.name == "en0" }) { return en0.ip }
        if let en = candidates.first(where: { $0.name.hasPrefix("en") }) { return en.ip }
        return candidates.first?.ip
    }

    nonisolated static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    // MARK: - Thread-safe media registry

    private final class MediaStore: @unchecked Sendable {
        private let lock = NSLock()
        private var tracks: [String: (url: URL, mime: String)] = [:]
        private var artworks: [String: Data] = [:]

        func setTrack(path: String, fileURL: URL, mimeType: String) {
            lock.lock()
            tracks = [path: (fileURL, mimeType)]
            lock.unlock()
        }

        func track(for path: String) -> (url: URL, mime: String)? {
            lock.lock()
            defer { lock.unlock() }
            return tracks[path]
        }

        func setArtwork(path: String, data: Data) {
            lock.lock()
            artworks = [path: data]
            lock.unlock()
        }

        func artwork(for path: String) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            return artworks[path]
        }

        func clear() {
            lock.lock()
            tracks.removeAll()
            artworks.removeAll()
            lock.unlock()
        }
    }

    // MARK: - HTTP/1.1 connection handler

    nonisolated private static func handleConnection(_ conn: NWConnection, store: MediaStore, queue: DispatchQueue) {
        conn.start(queue: queue)
        receiveRequest(conn: conn, buffer: Data(), store: store, queue: queue)
    }

    nonisolated private static func receiveRequest(conn: NWConnection, buffer: Data, store: MediaStore, queue: DispatchQueue) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            if error != nil {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }
            guard let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || acc.count > 65_536 {
                    conn.cancel()
                } else {
                    receiveRequest(conn: conn, buffer: acc, store: store, queue: queue)
                }
                return
            }
            guard let headerString = String(data: acc[..<headerEnd.lowerBound], encoding: .utf8) else {
                conn.cancel()
                return
            }
            serveHTTP(headerString: headerString, conn: conn, store: store, queue: queue)
        }
    }

    nonisolated private static func serveHTTP(headerString: String, conn: NWConnection, store: MediaStore, queue: DispatchQueue) {
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            conn.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimple(conn: conn, status: "400 Bad Request", body: Data())
            return
        }
        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1]).components(separatedBy: "?").first ?? String(parts[1])
        let headOnly = method == "HEAD"

        guard method == "GET" || method == "HEAD" else {
            sendSimple(conn: conn, status: "405 Method Not Allowed", body: Data())
            return
        }

        if let artwork = store.artwork(for: rawPath) {
            let header = "HTTP/1.1 200 OK\r\n" +
                "Content-Type: image/jpeg\r\n" +
                "Content-Length: \(artwork.count)\r\n" +
                "Cache-Control: no-cache\r\n" +
                "Connection: close\r\n\r\n"
            var payload = Data(header.utf8)
            if !headOnly { payload.append(artwork) }
            conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
            return
        }

        guard let entry = store.track(for: rawPath),
              let attrs = try? FileManager.default.attributesOfItem(atPath: entry.url.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize > 0 else {
            sendSimple(conn: conn, status: "404 Not Found", body: Data("Not Found".utf8))
            return
        }

        // Parse optional Range header: bytes=start-end
        var start: Int64 = 0
        var end: Int64 = fileSize - 1
        var isRange = false
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                let value = line.dropFirst(6).trimmingCharacters(in: .whitespaces).lowercased()
                if value.hasPrefix("bytes=") {
                    let spec = value.dropFirst(6)
                    let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
                    if bounds.count == 2 {
                        let s = Int64(bounds[0])
                        let e = Int64(bounds[1])
                        if let s {
                            start = max(0, min(s, fileSize - 1))
                            end = e.map { min($0, fileSize - 1) } ?? (fileSize - 1)
                            isRange = true
                        } else if let suffix = e, suffix > 0 {
                            start = max(0, fileSize - suffix)
                            end = fileSize - 1
                            isRange = true
                        }
                    }
                }
                break
            }
        }

        guard start <= end else {
            let header = "HTTP/1.1 416 Range Not Satisfiable\r\n" +
                "Content-Range: bytes */\(fileSize)\r\n" +
                "Connection: close\r\n\r\n"
            conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in conn.cancel() })
            return
        }

        let length = end - start + 1
        var header = isRange ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(entry.mime)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Length: \(length)\r\n"
        if isRange {
            header += "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n"
        }
        header += "Connection: close\r\n\r\n"

        if headOnly {
            conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in conn.cancel() })
            return
        }

        guard let handle = try? FileHandle(forReadingFrom: entry.url) else {
            sendSimple(conn: conn, status: "500 Internal Server Error", body: Data())
            return
        }
        do {
            try handle.seek(toOffset: UInt64(start))
        } catch {
            try? handle.close()
            sendSimple(conn: conn, status: "500 Internal Server Error", body: Data())
            return
        }

        conn.send(content: Data(header.utf8), completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            streamChunk(conn: conn, handle: handle, remaining: length)
        })
    }

    nonisolated private static func streamChunk(conn: NWConnection, handle: FileHandle, remaining: Int64) {
        if remaining <= 0 {
            try? handle.close()
            conn.cancel()
            return
        }
        let chunkSize = Int(min(65_536, remaining))
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: chunkSize) ?? Data()
        } catch {
            try? handle.close()
            conn.cancel()
            return
        }
        if chunk.isEmpty {
            try? handle.close()
            conn.cancel()
            return
        }
        conn.send(content: chunk, completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            streamChunk(conn: conn, handle: handle, remaining: remaining - Int64(chunk.count))
        })
    }

    nonisolated private static func sendSimple(conn: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\n" +
            "Content-Type: text/plain\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }
}
