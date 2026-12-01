import Foundation
import Testing
@testable import OpenBeosound

/// How much of a device's answer SpeakerAPI and the panel's proxy read, and for how long: a device on the
/// network can send an answer without end, or one byte now and then.
@Suite(.serialized) struct SpeakerAnswerTests {
    /// Stands in for a device: `/size/<n>` answers with n bytes, `/drip` sends a byte every 50 ms and never ends,
    /// `/stall` sends 100 bytes of a 1000-byte answer, `/silent` sends nothing. The last two then wait, with no
    /// timer firing meanwhile, until the caller leaves.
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
            } else if req.path == "/stall" || req.path == "/silent" {
                if req.path == "/stall" {
                    res.head(200, contentType: "application/json", contentLength: 1000)
                    res.write(Data(count: 100))
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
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

    /// How `fetch` failed, when it failed with a URLError.
    private static func failure(_ url: URL, request: TimeInterval, call: TimeInterval) async -> URLError? {
        do {
            _ = try await SpeakerAPI.fetch(URLRequest(url: url, timeoutInterval: request), timeout: call)
            return nil
        } catch {
            return error as? URLError
        }
    }

    /// A call that runs out of time says whether the device had begun to answer, whether its own deadline or the
    /// request's timeout ended it: "no answer" is wrong for a device that sent part of one.
    @Test func tellsAnIncompleteAnswerFromNone() async throws {
        let l = try await TestListener(serving: Device())
        let part = Task { await Self.failure(l.url("/stall"), request: 30, call: 1) }
        let none = Task { await Self.failure(l.url("/silent"), request: 30, call: 1) }
        let idle = Task { await Self.failure(l.url("/stall"), request: 1, call: 30) }
        let cases = [("part of the answer", await part.value, true), ("nothing", await none.value, false),
                     ("part of the answer, then silence", await idle.value, true)]
        for (name, error, begun) in cases {
            guard let error, error.code == .timedOut else { Issue.record("\(name): \(String(describing: error))"); continue }
            #expect(SpeakerAPI.answerBegun(error) == begun, "\(name)")
            #expect(SpeakerAPI.timeoutText(error, after: 1)
                    == (begun ? "the answer was not complete within 1 s" : "no answer within 1 s"), "\(name)")
            #expect(PanelBridge.timeoutMessage(error, seconds: 1)
                    == (begun ? "the speaker’s answer was not complete within 1 s" : "the speaker did not answer within 1 s"), "\(name)")
        }
    }

    /// A call ends at its deadline, give or take the 80 ms allowed for the transfer to end once it has passed. An
    /// ordinary timer may fire up to a tenth of its interval late, 0.4 s here and 1.5 s on a 15 s call, unless
    /// something else in the process wakes it sooner.
    @Test func endsAtItsDeadline() async throws {
        let l = try await TestListener(serving: Device())
        let deadline = 4.0
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await SpeakerAPI.fetch(URLRequest(url: l.url("/stall"), timeoutInterval: 60), timeout: deadline)
            Issue.record("an answer that stalled was read to its end")
        } catch {
            #expect((error as? URLError)?.code == .timedOut, "\(error)")
        }
        let late = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9 - deadline
        #expect(late >= 0 && late < 0.08, "ended \(late) s after its deadline")
    }
}
