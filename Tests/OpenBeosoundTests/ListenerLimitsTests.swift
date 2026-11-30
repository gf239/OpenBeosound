import Foundation
import Network
import Testing
@testable import OpenBeosound

/// The limits of both listeners: where the panel listener listens, how long a quiet client keeps its
/// connection, how many connections there can be and how much is queued for a client that does not read.
@Suite(.serialized) struct ListenerLimitsTests {
    /// Answers "ok" to every request, but only once `release()` has been called; until then each
    /// connection stays busy with its request.
    final class Gate: HTTPHandling, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var open = false
        private var count = 0
        var started: Int { lock.withLock { count } }

        func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
            await withCheckedContinuation { continuation in
                let go = lock.withLock { () -> Bool in
                    count += 1
                    if !open { waiting.append(continuation) }
                    return open
                }
                if go { continuation.resume() }
            }
            res.text(200, "ok")
        }

        func release() {
            let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                open = true
                defer { waiting = [] }
                return waiting
            }
            all.forEach { $0.resume() }
        }

        func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? { nil }
    }

    /// Answers every request with a body larger than the system buffers on a connection, and counts the requests.
    final class LargeAnswers: HTTPHandling, @unchecked Sendable {
        static let size = 16 * 1024 * 1024
        private let lock = NSLock()
        private var count = 0
        var started: Int { lock.withLock { count } }

        func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
            lock.withLock { count += 1 }
            res.data(200, Data(count: Self.size), contentType: "application/octet-stream")
        }

        func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? { nil }
    }

    private func waitUntil(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    /// Binding 127.0.0.1 is the only thing that keeps the panel listener, which controls every speaker, off the network.
    @Test func panelListenerBindsLoopbackOnly() {
        #expect(HTTPServer.parameters(port: 0, loopbackOnly: true).requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: .any))
        #expect(HTTPServer.parameters(port: 51234, loopbackOnly: true).requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: 51234))
        #expect(HTTPServer.parameters(port: 8790, loopbackOnly: false).requiredLocalEndpoint == nil)
    }

    @Test func closesAClientThatSendsNoRequest() async throws {
        let l = try await TestListener(serving: MediaBridge(), requestDeadline: 1)
        let silent = try l.connect()
        let partial = try l.connect()
        try partial.write(l.request("/static/beep-a.wav", complete: false))
        #expect(silent.closedByServer(within: 3))
        #expect(partial.closedByServer(within: 1))
        // A client that asks in time is answered, and gets the same time again for its next request.
        let asking = try l.connect()
        try asking.write(l.request("/info"))
        #expect(try asking.reply().status == 404)
        #expect(asking.closedByServer(within: 3))
    }

    @Test func capsOpenConnections() async throws {
        let l = try await TestListener(serving: MediaBridge())
        var open: [TestClient] = []
        for _ in 0..<HTTPServer.maxConnections {
            let c = try l.connect()
            try c.write(l.request("/info"))
            #expect(try c.reply().status == 404)
            open.append(c)
        }
        #expect(try l.connect().isRefused(l.request("/info")))
        // A connection that closes frees its place.
        open.removeLast()
        #expect(await waitUntil {
            guard let c = try? l.connect(), (try? c.write(l.request("/info"))) != nil else { return false }
            return (try? c.reply().status) == 404
        })
    }

    @Test func capsConnectionsPerClient() async throws {
        #expect(HTTPServer(port: 0, loopbackOnly: false, handler: MediaBridge()).connectionsPerClient == HTTPServer.maxConnectionsPerClient)
        #expect(HTTPServer(port: 0, loopbackOnly: true, handler: MediaBridge()).connectionsPerClient == nil)
        let gate = Gate()
        defer { gate.release() }
        let l = try await TestListener(serving: gate, connectionsPerClient: HTTPServer.maxConnectionsPerClient)
        var mine: [TestClient] = []
        for _ in 0..<HTTPServer.maxConnectionsPerClient {
            let c = try l.connect()
            try c.write(l.request("/"))
            mine.append(c)
        }
        #expect(await waitUntil { gate.started == HTTPServer.maxConnectionsPerClient })
        // Every connection of this address is busy with a request: one more is refused.
        #expect(try l.connect().isRefused(l.request("/")))
        gate.release()
        for c in mine { #expect(try c.reply().status == 200) }
        // Now they are idle, as a speaker's connections are after its downloads: a new one takes the place of one of them.
        // The listener counts an answer as sent a moment after the client has it, and refuses a new connection until
        // then, so this can take a few tries. A refused try closes nothing.
        var next: TestClient?
        #expect(await waitUntil {
            guard let c = try? l.connect(), (try? c.write(l.request("/"))) != nil, (try? c.reply().status) == 200 else { return false }
            next = c
            return true
        })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(next != nil && mine.filter { $0.closedByServer(within: 0.05) }.count == 1)
    }

    /// A client that sends requests one after another and reads nothing makes the listener hold one answer at a
    /// time, not one per request. Once it reads, every request is answered in turn.
    @Test func holdsOneAnswerForAClientThatDoesNotRead() async throws {
        let large = LargeAnswers()
        let l = try await TestListener(serving: large)
        let c = try l.connect(receiveBuffer: 64 * 1024)
        try c.write(String(repeating: l.request("/static/stereo-test.wav"), count: 4))
        #expect(await waitUntil { large.started >= 1 })
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(large.started == 1)
        for _ in 0..<4 {
            let reply = try c.reply()
            #expect(reply.status == 200 && reply.body.count == LargeAnswers.size)
        }
        #expect(large.started == 4)
    }
}
