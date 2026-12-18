import AVFoundation
import Foundation
import Network

/// Lends songs to network speakers over HTTP. It serves only files it was
/// given, each under its own unguessable path, and only while one is connected.
final class MediaServer: @unchecked Sendable {
    private struct Item {
        var file: URL
        var type: String
    }

    private let queue = DispatchQueue(label: "sonora.media-server")
    private var listener: NWListener?
    private var items: [(token: String, item: Item)] = []

    /// Starts listening and returns the port.
    func start() async throws -> UInt16 {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            self.readRequest(connection, Data())
        }
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<UInt16, Error>? = continuation
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    waiting?.resume(returning: listener.port?.rawValue ?? 0)
                    waiting = nil
                case .failed(let error), .waiting(let error):
                    waiting?.resume(throwing: error)
                    waiting = nil
                case .cancelled:
                    waiting?.resume(throwing: CancellationError())
                    waiting = nil
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.items = []
        }
    }

    /// Makes [file] available and returns its path.
    func share(_ file: URL, type: String) -> String {
        let token = (0..<4).map { _ in String(UInt32.random(in: .min ... .max), radix: 16) }.joined()
        queue.async {
            self.items.append((token, Item(file: file, type: type)))
            if self.items.count > 3 { self.items.removeFirst() }
        }
        return "/\(token)/song.\(file.pathExtension)"
    }

    // MARK: Requests

    private func readRequest(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self, error == nil, let data, soFar.count < 32_768 else { return connection.cancel() }
            let all = soFar + data
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(connection, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if done {
                connection.cancel()
            } else {
                self.readRequest(connection, all)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0] == "GET" || first[0] == "HEAD" else { return send(connection, "405 Method Not Allowed") }
        let token = first[1].split(separator: "/").first.map(String.init)
        guard let item = items.first(where: { $0.token == token })?.item,
              let handle = try? FileHandle(forReadingFrom: item.file),
              let size = try? handle.seekToEnd(), size > 0 else { return send(connection, "404 Not Found") }

        var range = 0..<size
        var partial = false
        if let header = lines.first(where: { $0.lowercased().hasPrefix("range:") })?.lowercased(),
           let spec = header.components(separatedBy: "bytes=").last?.split(separator: "-", omittingEmptySubsequences: false), spec.count == 2 {
            let from = UInt64(spec[0].trimmingCharacters(in: .whitespaces))
            let to = UInt64(spec[1].trimmingCharacters(in: .whitespaces))
            if let from {
                guard from < size, (to ?? size) >= from else { return send(connection, "416 Range Not Satisfiable", ["Content-Range: bytes */\(size)"]) }
                range = from..<min((to ?? size - 1) + 1, size)
                partial = true
            } else if let to, to > 0 {
                range = (size - min(to, size))..<size
                partial = true
            }
        }
        var headers = ["Content-Type: \(item.type)", "Content-Length: \(range.count)", "Accept-Ranges: bytes",
                       "Access-Control-Allow-Origin: *", "transferMode.dlna.org: Streaming",
                       "contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_FLAGS=01700000000000000000000000000000"]
        if partial { headers.append("Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(size)") }
        let head = first[0] == "HEAD"
        send(connection, partial ? "206 Partial Content" : "200 OK", headers, close: head) { [weak self] in
            guard !head, (try? handle.seek(toOffset: range.lowerBound)) != nil else { return }
            self?.stream(handle, left: range.count, to: connection)
        }
    }

    private func send(_ connection: NWConnection, _ status: String, _ headers: [String] = ["Content-Length: 0"],
                      close: Bool = true, then: (() -> Void)? = nil) {
        let text = (["HTTP/1.1 \(status)"] + headers + ["Connection: close"]).joined(separator: "\r\n") + "\r\n\r\n"
        connection.send(content: Data(text.utf8), isComplete: close, completion: .contentProcessed { error in
            if error != nil || close { connection.cancel() } else { then?() }
        })
    }

    private func stream(_ handle: FileHandle, left: Int, to connection: NWConnection) {
        guard left > 0, let chunk = try? handle.read(upToCount: min(left, 262_144)), !chunk.isEmpty else {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { connection.cancel() } else { self?.stream(handle, left: left - chunk.count, to: connection) }
        })
    }

    // MARK: Formats

    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cast", isDirectory: true)

    /// [file] as plain 16-bit WAV, which every DLNA speaker can play.
    static func wav(of file: URL) async throws -> URL {
        try await Task.detached {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = try AVAudioFile(forReading: file)
            let format = source.processingFormat
            let copy = folder.appendingPathComponent("\(UUID().uuidString).wav")
            let target = try AVAudioFile(forWriting: copy, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { throw RemoteError("Couldn't convert the song.") }
            while source.framePosition < source.length {
                try Task.checkCancellation()
                try source.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try target.write(from: buffer)
            }
            return copy
        }.value
    }

    /// The type to serve [file] as when a Chromecast can play it as it is.
    static func castType(of file: URL) -> String? {
        let format = (try? AVAudioFile(forReading: file))?.fileFormat.settings[AVFormatIDKey] as? UInt32
        return switch format {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: file.pathExtension == "aac" ? "audio/aac" : "audio/mp4"
        case kAudioFormatMPEGLayer3: "audio/mpeg"
        // Inside an MP4 a speaker may not take it, so that is converted.
        case kAudioFormatFLAC: file.pathExtension == "flac" ? "audio/flac" : nil
        default: nil
        }
    }

    /// This Mac's address as [host] sees it.
    static func localAddress(reaching host: String) -> String? {
        var peer = sockaddr_in()
        peer.sin_family = sa_family_t(AF_INET)
        peer.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, host, &peer.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        // Connecting a datagram socket sends nothing; it only picks the route.
        let connected = withUnsafePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) } }
        var mine = sockaddr_in()
        let named = withUnsafeMutablePointer(to: &mine) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
        guard connected == 0, named == 0 else { return nil }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        return inet_ntop(AF_INET, &mine.sin_addr, &text, socklen_t(INET_ADDRSTRLEN)).map { String(cString: $0) }
    }
}

struct RemoteError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
