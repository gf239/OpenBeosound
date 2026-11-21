import CryptoKit
import Foundation

// RFC 6455 framing for the browser side of /ws/<ip>, and the upstream half that bridges it to the
// speaker's notification socket on ws://<ip>:9339/.
//
// The page opens one socket per speaker and parses the speaker's JSON itself, so the bridge stays dumb:
// text in, text out, verbatim. The only frame this file invents is the ProxyError event the page already
// knows how to log when the upstream dies.

enum WSFrame: Equatable {
    case text(String)
    case binary(Data)
    case close(code: UInt16?, reason: String)
    case ping(Data)
    case pong(Data)
}

enum WSFraming {
    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// The speaker's events are small JSON objects; nothing legitimate on this bridge is bigger.
    static let maxPayloadBytes = 4 * 1024 * 1024

    private enum Opcode {
        static let continuation: UInt8 = 0x0
        static let text: UInt8 = 0x1
        static let binary: UInt8 = 0x2
        static let close: UInt8 = 0x8
        static let ping: UInt8 = 0x9
        static let pong: UInt8 = 0xA
    }

    static func acceptKey(for clientKey: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((clientKey + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    /// Server → client, so the frame is never masked and never fragmented.
    static func encode(_ frame: WSFrame) -> Data {
        let opcode: UInt8
        let payload: Data
        switch frame {
        case .text(let string):
            opcode = Opcode.text
            payload = Data(string.utf8)
        case .binary(let data):
            opcode = Opcode.binary
            payload = data
        case .close(let code, let reason):
            opcode = Opcode.close
            if let code {
                var body = Data([UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code)])
                body.append(clamped(reason, toBytes: 123))
                payload = body
            } else {
                payload = Data()   // an empty close body means "no status code", which is not the same as code 1005
            }
        case .ping(let data):
            opcode = Opcode.ping
            payload = data.prefix(125)
        case .pong(let data):
            opcode = Opcode.pong
            payload = data.prefix(125)
        }

        var out = Data([0x80 | opcode])
        let count = payload.count
        if count < 126 {
            out.append(UInt8(count))
        } else if count <= 0xFFFF {
            out.append(126)
            out.append(UInt8(truncatingIfNeeded: count >> 8))
            out.append(UInt8(truncatingIfNeeded: count))
        } else {
            out.append(127)
            let wide = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8(truncatingIfNeeded: wide >> UInt64(shift)))
            }
        }
        out.append(payload)
        return out
    }

    /// Decodes as many complete frames as the buffer holds. Returns them plus how many bytes to drop
    /// from the front of the buffer. A partial frame at the end consumes nothing.
    ///
    /// A fragmented message consumes nothing until its final frame arrives, so the caller keeps feeding
    /// the same growing buffer and reassembly needs no state between calls. Control frames that land in
    /// the middle of such a message are held back until it completes, so re-parsing never delivers them
    /// twice. A returned close frame is the codec's verdict — send it and drop the connection.
    static func decode(_ buffer: Data) -> (frames: [WSFrame], consumed: Int) {
        var frames: [WSFrame] = []
        var held: [WSFrame] = []          // control frames seen inside an unfinished message
        var fragmentOpcode: UInt8 = 0     // 0 = no message in progress
        var fragment = Data()
        var consumed = 0
        var offset = 0
        let base = buffer.startIndex
        let total = buffer.count

        func byte(_ index: Int) -> UInt8 { buffer[base + index] }

        func fail(_ code: UInt16, _ reason: String) -> (frames: [WSFrame], consumed: Int) {
            frames.append(.close(code: code, reason: reason))
            return (frames, total)   // the connection is over, so nothing left in the buffer matters
        }

        func message(_ opcode: UInt8, _ data: Data) -> WSFrame? {
            if opcode == Opcode.binary { return .binary(data) }
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            return .text(text)
        }

        while true {
            guard total - offset >= 2 else { break }
            let first = byte(offset)
            let second = byte(offset + 1)
            guard first & 0x70 == 0 else { return fail(1002, "reserved bits set") }

            let isFinal = first & 0x80 != 0
            let opcode = first & 0x0F
            let isMasked = second & 0x80 != 0
            var length = UInt64(second & 0x7F)
            var cursor = offset + 2

            if length == 126 {
                guard total - cursor >= 2 else { break }
                length = UInt64(byte(cursor)) << 8 | UInt64(byte(cursor + 1))
                cursor += 2
            } else if length == 127 {
                guard total - cursor >= 8 else { break }
                var wide: UInt64 = 0
                for index in 0..<8 { wide = wide << 8 | UInt64(byte(cursor + index)) }
                length = wide
                cursor += 8
            }

            if opcode & 0x8 != 0 {
                guard isFinal else { return fail(1002, "fragmented control frame") }
                guard length <= 125 else { return fail(1002, "control frame payload over 125 bytes") }
            }
            guard length <= UInt64(maxPayloadBytes) else { return fail(1009, "message too big") }
            guard isMasked else { return fail(1002, "client frame is not masked") }

            guard total - cursor >= 4 else { break }
            let key = [byte(cursor), byte(cursor + 1), byte(cursor + 2), byte(cursor + 3)]
            cursor += 4

            let count = Int(length)
            guard total - cursor >= count else { break }
            var payload = Data(buffer[(base + cursor) ..< (base + cursor + count)])
            if count > 0 {
                payload.withUnsafeMutableBytes { raw in
                    guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    for index in 0..<count { bytes[index] ^= key[index & 3] }
                }
            }
            cursor += count

            switch opcode {
            case Opcode.continuation:
                guard fragmentOpcode != 0 else { return fail(1002, "continuation without a start frame") }
                guard fragment.count + count <= maxPayloadBytes else { return fail(1009, "message too big") }
                fragment.append(payload)
                if isFinal {
                    guard let whole = message(fragmentOpcode, fragment) else { return fail(1007, "invalid UTF-8") }
                    frames.append(contentsOf: held)
                    held.removeAll()
                    frames.append(whole)
                    fragmentOpcode = 0
                    fragment = Data()
                    consumed = cursor
                }

            case Opcode.text, Opcode.binary:
                guard fragmentOpcode == 0 else { return fail(1002, "data frame inside a fragmented message") }
                if isFinal {
                    guard let whole = message(opcode, payload) else { return fail(1007, "invalid UTF-8") }
                    frames.append(whole)
                    consumed = cursor
                } else {
                    fragmentOpcode = opcode
                    fragment = payload
                }

            case Opcode.close:
                frames.append(contentsOf: held)
                if payload.isEmpty {
                    frames.append(.close(code: nil, reason: ""))
                } else if payload.count == 1 {
                    return fail(1002, "close frame with a one-byte payload")
                } else {
                    let start = payload.startIndex
                    let code = UInt16(payload[start]) << 8 | UInt16(payload[start + 1])
                    guard let reason = String(data: Data(payload[(start + 2)...]), encoding: .utf8) else {
                        return fail(1007, "invalid UTF-8 in a close reason")
                    }
                    frames.append(.close(code: code, reason: reason))
                }
                return (frames, total)

            case Opcode.ping:
                if fragmentOpcode == 0 { frames.append(.ping(payload)); consumed = cursor } else { held.append(.ping(payload)) }

            case Opcode.pong:
                if fragmentOpcode == 0 { frames.append(.pong(payload)); consumed = cursor } else { held.append(.pong(payload)) }

            default:
                return fail(1002, "unknown opcode")
            }

            offset = cursor
        }

        return (frames, consumed)
    }

    /// Close reasons are capped at 123 bytes; cut on a character boundary so the text stays valid UTF-8.
    private static func clamped(_ reason: String, toBytes limit: Int) -> Data {
        var text = reason
        while text.utf8.count > limit { text.removeLast() }
        return Data(text.utf8)
    }
}
