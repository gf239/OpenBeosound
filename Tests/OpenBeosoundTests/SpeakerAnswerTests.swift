import Foundation
import Testing
@testable import OpenBeosound

/// How much of a device's answer SpeakerAPI and the panel's proxy read, and for how long: a device on the
/// network can send an answer without end, or one byte now and then.
@Suite(.serialized) struct SpeakerAnswerTests {
    /// Stands in for a device: `/size/<n>` answers with n bytes, `/drip` sends a byte every 50 ms and never ends.
    final class Device: HTTPHandling, @unchecked Sendable {
        func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
            if req.path.hasPrefix("/size/"), let n = Int(req.path.dropFirst("/size/".count)) {
                res.data(200, Data(count: n), contentType: "application/json")
            } else if req.path == "/drip" {
                res.head(200, contentType: "application/json", contentLength: nil)
                while !res.isCancelled && !Task.isCancelled {
                    res.write(Data(" ".utf8))
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            } else {
                res.error(404, "not found")
            }
        }

        func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? { nil }
    }

    @Test func readsAnswersUpToTheLimit() async throws {
        let l = try await TestListener(serving: Device())
        let limit = SpeakerAPI.maxAnswerBytes
        let (data, response) = try await SpeakerAPI.fetch(URLRequest(url: l.url("/size/\(limit)")), timeout: 10)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data.count == limit)
        await #expect {
            _ = try await SpeakerAPI.fetch(URLRequest(url: l.url("/size/\(limit + 1)")), timeout: 10)
        } throws: { error in
            (error as? URLError)?.code == .dataLengthExceedsMaximum
        }
    }

    /// A device that keeps sending is never silent, so the request's own timeout never ends it.
    @Test func endsAnAnswerThatOutlastsItsTimeout() async throws {
        let l = try await TestListener(serving: Device())
        let started = Date()
        let fetching = Task { try await SpeakerAPI.fetch(URLRequest(url: l.url("/drip"), timeoutInterval: 1), timeout: 1) }
        // Stands in for the limit, should it ever be gone: without either the transfer never ends.
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 10_000_000_000)
            fetching.cancel()
        }
        defer { watchdog.cancel() }
        switch await fetching.result {
        case .success: Issue.record("an answer without end was read to its end")
        case .failure(let error): #expect((error as? URLError)?.code == .timedOut, "\(error)")
        }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// A call ends as soon as its task is cancelled, whether its transfer has begun or not: a poll that stops
    /// must not wait for the timeout of a call it no longer needs.
    @Test func endsWhenItsTaskIsCancelled() async throws {
        let l = try await TestListener(serving: Device())
        let started = Date()
        let before = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SpeakerAPI.fetch(URLRequest(url: l.url("/drip")), timeout: 20)
        }
        let during = Task { try await SpeakerAPI.fetch(URLRequest(url: l.url("/drip")), timeout: 20) }
        try await Task.sleep(nanoseconds: 300_000_000)
        during.cancel()
        for call in [before, during] {
            switch await call.result {
            case .success: Issue.record("a cancelled call was read to its end")
            case .failure(let error): #expect((error as? URLError)?.code == .cancelled, "\(error)")
            }
        }
        #expect(Date().timeIntervalSince(started) < 5)
    }
}
