import Foundation
import Testing
@testable import OpenBeosound

@Suite struct WebSocketFramingTests {
    /// A frame as a browser sends it: masked, as RFC 6455 requires of clients.
    private func clientFrame(_ text: String, mask: [UInt8] = [0x37, 0xfa, 0x21, 0x3d]) -> Data {
        let payload = Array(text.utf8)
        var frame: [UInt8] = [0x81]
        if payload.count < 126 {
            frame.append(0x80 | UInt8(payload.count))
        } else {
            frame += [0x80 | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)]
        }
        frame += mask
        frame += payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }
        return Data(frame)
    }

    @Test func acceptKeyMatchesRFC6455() {
        #expect(WSFraming.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func decodesAMaskedClientFrame() {
        let data = clientFrame("Hi")
        let (frames, consumed) = WSFraming.decode(data)
        #expect(frames == [.text("Hi")])
        #expect(consumed == data.count)
    }

    @Test func decodesTwoFramesInOneRead() {
        let data = clientFrame("one") + clientFrame("two")
        let (frames, consumed) = WSFraming.decode(data)
        #expect(frames == [.text("one"), .text("two")])
        #expect(consumed == data.count)
    }

    @Test func waitsForTheRestOfAFrame() {
        let data = clientFrame(String(repeating: "x", count: 300))
        let (frames, consumed) = WSFraming.decode(data.prefix(10))
        #expect(frames.isEmpty)
        #expect(consumed == 0)
    }

    @Test func refusesUnmaskedClientFrames() {
        let (frames, _) = WSFraming.decode(WSFraming.encode(.text("hello")))
        #expect(frames == [.close(code: 1002, reason: "client frame is not masked")])
    }

    @Test func refusesAMessageOverTheCap() {
        // A masked text frame of 4 MiB and one byte, cut off after its 64-bit length.
        let (frames, _) = WSFraming.decode(Data([0x81, 0xFF, 0, 0, 0, 0, 0, 0x40, 0, 1]))
        #expect(frames == [.close(code: 1009, reason: "message too big")])
    }

    @Test func serverFramesAreUnmasked() {
        let data = WSFraming.encode(.text("hello"))
        #expect(data.count == 2 + 5)
        #expect(data[data.startIndex] == 0x81 && data[data.startIndex + 1] == 5)
    }

    @Test func rejectsReservedBits() {
        let (frames, _) = WSFraming.decode(Data([0xF1, 0x80, 0, 0, 0, 0]))
        guard case .close(let code, _)? = frames.first else { Issue.record("expected a close frame"); return }
        #expect(code == 1002)
    }
}
