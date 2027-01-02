import Foundation

/// Minimal zero-dependency protobuf codec for Google Cast V2 `CastMessage`
/// (`extensions.api.cast_channel.CastMessage`).
enum CastNamespace {
    static let connection = "urn:x-cast:com.google.cast.tp.connection"
    static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    static let receiver = "urn:x-cast:com.google.cast.receiver"
    static let media = "urn:x-cast:com.google.cast.media"

    /// Default Media Receiver App ID (matches Android `CastOptionsProvider`).
    static let defaultMediaReceiverAppId = "CC1AD845"
}

struct CastMessage: Sendable {
    var protocolVersion: UInt64 = 0 // CASTV2_1_0
    var sourceId: String
    var destinationId: String
    var namespace: String
    var payloadType: UInt64 = 0 // STRING = 0, BINARY = 1
    var payloadUtf8: String?
    var payloadBinary: Data?

    /// Encodes the message into raw protobuf wire bytes.
    func encode() -> Data {
        var out = Data()
        appendVarintField(1, protocolVersion, to: &out)
        appendStringField(2, sourceId, to: &out)
        appendStringField(3, destinationId, to: &out)
        appendStringField(4, namespace, to: &out)
        appendVarintField(5, payloadType, to: &out)
        if let payloadUtf8 {
            appendStringField(6, payloadUtf8, to: &out)
        }
        if let payloadBinary {
            appendBytesField(7, payloadBinary, to: &out)
        }
        return out
    }

    /// Encodes with the 4-byte big-endian length prefix required by Cast V2 TLS framing.
    func framed() -> Data {
        let body = encode()
        var len = UInt32(body.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(body)
        return frame
    }

    static func decode(_ data: Data) -> CastMessage? {
        var index = data.startIndex
        var protocolVersion: UInt64 = 0
        var sourceId = ""
        var destinationId = ""
        var namespace = ""
        var payloadType: UInt64 = 0
        var payloadUtf8: String?
        var payloadBinary: Data?

        while index < data.endIndex {
            guard let tag = readVarint(data, index: &index) else { return nil }
            let fieldNumber = tag >> 3
            let wireType = tag & 0x07

            switch wireType {
            case 0: // varint
                guard let value = readVarint(data, index: &index) else { return nil }
                if fieldNumber == 1 { protocolVersion = value }
                else if fieldNumber == 5 { payloadType = value }
            case 2: // length-delimited
                guard let len = readVarint(data, index: &index) else { return nil }
                let end = index + Int(len)
                guard end <= data.endIndex else { return nil }
                let slice = data[index..<end]
                index = end
                switch fieldNumber {
                case 2: sourceId = String(data: slice, encoding: .utf8) ?? ""
                case 3: destinationId = String(data: slice, encoding: .utf8) ?? ""
                case 4: namespace = String(data: slice, encoding: .utf8) ?? ""
                case 6: payloadUtf8 = String(data: slice, encoding: .utf8)
                case 7: payloadBinary = Data(slice)
                default: break
                }
            case 1: // 64-bit
                index += 8
                if index > data.endIndex { return nil }
            case 5: // 32-bit
                index += 4
                if index > data.endIndex { return nil }
            default:
                return nil
            }
        }

        return CastMessage(
            protocolVersion: protocolVersion,
            sourceId: sourceId,
            destinationId: destinationId,
            namespace: namespace,
            payloadType: payloadType,
            payloadUtf8: payloadUtf8,
            payloadBinary: payloadBinary
        )
    }

    // MARK: - Wire helpers

    private func appendVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            data.append(byte)
            if v == 0 { break }
        }
    }

    private func appendVarintField(_ field: UInt64, _ value: UInt64, to data: inout Data) {
        appendVarint((field << 3) | 0, to: &data)
        appendVarint(value, to: &data)
    }

    private func appendBytesField(_ field: UInt64, _ bytes: Data, to data: inout Data) {
        appendVarint((field << 3) | 2, to: &data)
        appendVarint(UInt64(bytes.count), to: &data)
        data.append(bytes)
    }

    private func appendStringField(_ field: UInt64, _ value: String, to data: inout Data) {
        appendBytesField(field, Data(value.utf8), to: &data)
    }

    private static func readVarint(_ data: Data, index: inout Data.Index) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < data.endIndex {
            let byte = data[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 { return result }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }
}
