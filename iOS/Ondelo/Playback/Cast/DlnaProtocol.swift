import Foundation

/// Pure UPnP AV / DLNA MediaRenderer protocol helpers: SSDP discovery,
/// XML device description parsing with SSRF host validation, DIDL-Lite
/// metadata, and SOAP AVTransport/RenderingControl envelopes.
enum DlnaProtocol {
    static let ssdpAddress = "239.255.255.250"
    static let ssdpPort: UInt16 = 1900

    static let serviceAVTransport = "urn:schemas-upnp-org:service:AVTransport:1"
    static let serviceRenderingControl = "urn:schemas-upnp-org:service:RenderingControl:1"

    static let searchTargets = [
        "urn:schemas-upnp-org:device:MediaRenderer:1",
        "ssdp:all",
        "upnp:rootdevice",
    ]

    struct RemoteRenderer {
        let udn: String?
        let friendlyName: String
        let avControl: String
        let rcControl: String?
    }

    static func buildSsdpQuery(searchTarget: String, mxSeconds: Int = 2) -> String {
        "M-SEARCH * HTTP/1.1\r\n" +
            "HOST: \(ssdpAddress):\(ssdpPort)\r\n" +
            "MAN: \"ssdp:discover\"\r\n" +
            "MX: \(mxSeconds)\r\n" +
            "ST: \(searchTarget)\r\n\r\n"
    }

    static func extractSsdpLocation(from response: String) -> String? {
        for line in response.components(separatedBy: CharacterSet.newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("location:") {
                let value = trimmed.dropFirst(9).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    static func parseRemoteDescription(xml: String) -> RemoteRenderer? {
        guard let name = firstTag("friendlyName", in: xml)?.nonEmpty else { return nil }
        let services = allMatches("<(?:\\w+:)?service(?:\\s[^>]*)?>([\\s\\S]*?)</(?:\\w+:)?service>", in: xml)

        func controlURL(for kind: String) -> String? {
            for service in services {
                if let type = firstTag("serviceType", in: service), type.contains(":service:\(kind):"),
                   let ctrl = firstTag("controlURL", in: service)?.nonEmpty {
                    return ctrl
                }
            }
            return nil
        }

        guard let av = controlURL(for: "AVTransport") else { return nil }
        return RemoteRenderer(
            udn: firstTag("UDN", in: xml)?.nonEmpty,
            friendlyName: name,
            avControl: av,
            rcControl: controlURL(for: "RenderingControl")
        )
    }

    /// Resolves a UPnP `<controlURL>` against the device description URL,
    /// dropping any absolute URL pointing at a different host to avoid SSRF.
    static func resolveTrustedControlURL(raw: String, locationURL: URL, expectedHost: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            let path = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            var components = URLComponents(url: locationURL, resolvingAgainstBaseURL: false)
            components?.path = path
            components?.query = nil
            components?.fragment = nil
            return components?.url
        }
        guard let url = URL(string: trimmed), url.host == expectedHost else { return nil }
        return url
    }

    // MARK: - SOAP Envelopes

    static func setAVTransportURIEnvelope(streamURL: String, mimeType: String, song: Song?, artworkURL: String?) -> String {
        let didl = didlLiteMetadata(streamURL: streamURL, mimeType: mimeType, song: song, artworkURL: artworkURL)
        return soapEnvelope(service: serviceAVTransport, action: "SetAVTransportURI") {
            "<InstanceID>0</InstanceID>" +
                "<CurrentURI>\(xmlEscape(streamURL))</CurrentURI>" +
                "<CurrentURIMetaData>\(xmlEscape(didl))</CurrentURIMetaData>"
        }
    }

    static func playEnvelope() -> String {
        soapEnvelope(service: serviceAVTransport, action: "Play") {
            "<InstanceID>0</InstanceID><Speed>1</Speed>"
        }
    }

    static func pauseEnvelope() -> String {
        soapEnvelope(service: serviceAVTransport, action: "Pause") {
            "<InstanceID>0</InstanceID>"
        }
    }

    static func stopEnvelope() -> String {
        soapEnvelope(service: serviceAVTransport, action: "Stop") {
            "<InstanceID>0</InstanceID>"
        }
    }

    static func seekEnvelope(seconds: Double) -> String {
        soapEnvelope(service: serviceAVTransport, action: "Seek") {
            "<InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>\(formatTime(seconds))</Target>"
        }
    }

    static func getPositionInfoEnvelope() -> String {
        soapEnvelope(service: serviceAVTransport, action: "GetPositionInfo") {
            "<InstanceID>0</InstanceID>"
        }
    }

    static func getTransportInfoEnvelope() -> String {
        soapEnvelope(service: serviceAVTransport, action: "GetTransportInfo") {
            "<InstanceID>0</InstanceID>"
        }
    }

    static func getVolumeEnvelope() -> String {
        soapEnvelope(service: serviceRenderingControl, action: "GetVolume") {
            "<InstanceID>0</InstanceID><Channel>Master</Channel>"
        }
    }

    static func setVolumeEnvelope(percent: Int) -> String {
        let clamped = max(0, min(100, percent))
        return soapEnvelope(service: serviceRenderingControl, action: "SetVolume") {
            "<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>\(clamped)</DesiredVolume>"
        }
    }

    // MARK: - SOAP Response Parsers

    static func parsePositionInfo(xml: String) -> (position: Double?, duration: Double?) {
        let rel = firstTag("RelTime", in: xml).flatMap(parseTime)
        let dur = firstTag("TrackDuration", in: xml).flatMap(parseTime)
        return (rel, dur)
    }

    static func parseTransportState(xml: String) -> String? {
        firstTag("CurrentTransportState", in: xml)?.uppercased()
    }

    static func parseVolume(xml: String) -> Double? {
        guard let raw = firstTag("CurrentVolume", in: xml), let value = Double(raw) else { return nil }
        return max(0, min(1, value / 100.0))
    }

    // MARK: - Helpers

    private static func didlLiteMetadata(streamURL: String, mimeType: String, song: Song?, artworkURL: String?) -> String {
        let title = xmlEscape(song?.title ?? "Ondelo")
        let artist = xmlEscape(song?.artist ?? "")
        let album = xmlEscape(song?.albumName ?? "")
        var artTag = ""
        if let artworkURL, !artworkURL.isEmpty {
            artTag = "<upnp:albumArtURI>\(xmlEscape(artworkURL))</upnp:albumArtURI>"
        }
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
            "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
            "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
            "<item id=\"0\" parentID=\"-1\" restricted=\"1\">" +
            "<dc:title>\(title)</dc:title>" +
            "<dc:creator>\(artist)</dc:creator>" +
            "<upnp:artist>\(artist)</upnp:artist>" +
            "<upnp:album>\(album)</upnp:album>" +
            artTag +
            "<upnp:class>object.item.audioItem.musicTrack</upnp:class>" +
            "<res protocolInfo=\"http-get:*:\(mimeType):*\">\(xmlEscape(streamURL))</res>" +
            "</item></DIDL-Lite>"
    }

    private static func soapEnvelope(service: String, action: String, body: () -> String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            "<s:Body><u:\(action) xmlns:u=\"\(service)\">" +
            body() +
            "</u:\(action)></s:Body></s:Envelope>"
    }

    static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func xmlUnescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func firstTag(_ tag: String, in xml: String) -> String? {
        let pattern = "<(?:\\w+:)?\(tag)(?:\\s[^>]*)?>([\\s\\S]*?)</(?:\\w+:)?\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else { return nil }
        return xmlUnescape(String(xml[range])).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func allMatches(_ pattern: String, in xml: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            guard let range = Range($0.range(at: 1), in: xml) else { return nil }
            return String(xml[range])
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    private static func parseTime(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "NOT_IMPLEMENTED" else { return nil }
        let parts = trimmed.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
