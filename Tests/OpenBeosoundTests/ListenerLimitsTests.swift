import Foundation
import Network
import Testing
@testable import OpenBeosound

/// The limits of both listeners: where the panel listener listens, how long a quiet client keeps its
/// connection, how many connections there can be, which one makes room for a new one and how much is
/// queued for a client that does not read.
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

    /// Answers `/hold` as `Gate` does and `/large` as `LargeAnswers` does, anything else with "ok" at once.
    final class Mixed: HTTPHandling, @unchecked Sendable {
        let gate = Gate()
        private let large = LargeAnswers()
        private let lock = NSLock()
        private var done = 0
        /// Answers handed to the listener in full, sent or not.
        var finished: Int { lock.withLock { done } }

        func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
            switch req.path {
            case "/hold": await gate.handle(req, res)
            case "/large": await large.handle(req, res)
            default: res.text(200, "ok")
            }
            lock.withLock { done += 1 }
        }

        func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? { nil }
    }

    /// What a connection that has answered a request can be busy with again.
    enum Work: CaseIterable, Sendable { case reading, parsing, answering, sending }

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

    /// A connection that has not answered a request yet is never closed for another of its address: its first
    /// request may be on the way. With every connection of the address waiting for one, a new one is refused.
    @Test func keepsConnectionsThatHaveNotAnswered() async throws {
        let cap = HTTPServer.maxConnectionsPerClient
        let l = try await TestListener(serving: MediaBridge(), connectionsPerClient: cap)
        var waiting: [TestClient] = []
        for _ in 0..<cap { waiting.append(try l.connect()) }
        #expect(await waitUntil { l.server.openConnections == cap })
        #expect(try l.connect().isRefused(l.request("/info")))
        for c in waiting {
            try c.write(l.request("/info"))
            #expect(try c.reply().status == 404)
        }
    }

    /// A new connection takes the place of the one its address has left idle longest, so the connections a
    /// client used last stay open.
    @Test func replacesTheConnectionIdleLongest() async throws {
        let cap = HTTPServer.maxConnectionsPerClient
        let l = try await TestListener(serving: MediaBridge(), connectionsPerClient: cap)
        var mine: [TestClient] = []
        for _ in 0..<cap {
            let c = try l.connect()
            try c.write(l.request("/info"))
            #expect(try c.reply().status == 404)
            mine.append(c)
        }
        for _ in 0..<3 {
            var next: TestClient?
            #expect(await waitUntil {
                guard let c = try? l.connect(), (try? c.write(l.request("/info"))) != nil, (try? c.reply().status) == 404 else { return false }
                next = c
                return true
            })
            guard let newest = next else { return }
            #expect(mine[0].closedByServer(within: 1))
            #expect(!mine.dropFirst().contains { $0.closedByServer(within: 0.05) })
            mine.removeFirst()
            mine.append(newest)
        }
    }

    /// A connection that is busy again, with its next request or still sending its last answer, is never closed
    /// for a newcomer, though its client had left it idle longest: the next one idle longest goes instead, and the
    /// busy one still answers.
    @Test(arguments: Work.allCases) func keepsABusyConnection(_ work: Work) async throws {
        let mixed = Mixed()
        defer { mixed.gate.release() }
        let l = try await TestListener(serving: mixed, connectionsPerClient: HTTPServer.maxConnectionsPerClient)
        // With a 64 KB receive buffer the 16 MB answer is still being sent while the client does not read. The first
        // answer is finished before the others begin, so this connection is the one idle longest.
        let first = try l.connect(receiveBuffer: work == .sending ? 64 * 1024 : nil)
        try first.write(l.request(work == .sending ? "/large" : "/"))
        #expect(await waitUntil { mixed.finished == 1 })
        if work != .sending { #expect(try first.reply().status == 200) }
        var others: [TestClient] = []
        for _ in 1..<HTTPServer.maxConnectionsPerClient {
            let c = try l.connect()
            try c.write(l.request("/"))
            #expect(try c.reply().status == 200)
            others.append(c)
        }
        // Until the listener counts each of these answers as sent (see capsConnectionsPerClient).
        try await Task.sleep(nanoseconds: 200_000_000)
        switch work {
        case .reading:
            try first.write(l.request("/", complete: false))
            try await Task.sleep(nanoseconds: 100_000_000)
        case .parsing:
            // Reading 30,000 query parameters takes tens of milliseconds after the request has left the buffer,
            // and the newcomer usually comes meanwhile. All of the head but the blank line that ends it is sent
            // first, so the connection is busy throughout.
            try first.write(l.request("/?" + String(repeating: "a&", count: 30_000), complete: false))
            try await Task.sleep(nanoseconds: 100_000_000)
            try first.write("\r\n")
            try await Task.sleep(nanoseconds: 30_000_000)
        case .answering:
            try first.write(l.request("/hold"))
            #expect(await waitUntil { mixed.gate.started == 1 })
        case .sending:
            break
        }
        let newcomer = try l.connect()
        try newcomer.write(l.request("/"))
        #expect(try newcomer.reply().status == 200)
        #expect(others[0].closedByServer(within: 1))
        switch work {
        case .reading: try first.write("\r\n")
        case .answering: mixed.gate.release()
        case .parsing, .sending: break
        }
        let reply = try first.reply()
        #expect(reply.status == 200 && reply.body.count == (work == .sending ? LargeAnswers.size : 2))
    }

    /// A connection is idle from the moment the last byte of its answer was sent, not from when the answer was handed
    /// over. Here the first answer is handed over first and read last, so a newcomer takes the place of the next one.
    @Test func ranksByWhenTheLastAnswerWasSent() async throws {
        let mixed = Mixed()
        let l = try await TestListener(serving: mixed, connectionsPerClient: HTTPServer.maxConnectionsPerClient)
        // With a 64 KB receive buffer the 16 MB answer is sent only as fast as the client reads it.
        let first = try l.connect(receiveBuffer: 64 * 1024)
        try first.write(l.request("/large"))
        #expect(await waitUntil { mixed.finished == 1 })
        var others: [TestClient] = []
        for _ in 1..<HTTPServer.maxConnectionsPerClient {
            let c = try l.connect()
            try c.write(l.request("/"))
            #expect(try c.reply().status == 200)
            others.append(c)
        }
        // Until the listener counts each of these answers as sent (see capsConnectionsPerClient).
        try await Task.sleep(nanoseconds: 200_000_000)
        let large = try first.reply()
        #expect(large.status == 200 && large.body.count == LargeAnswers.size)
        try await Task.sleep(nanoseconds: 300_000_000)
        let newcomer = try l.connect()
        try newcomer.write(l.request("/"))
        #expect(try newcomer.reply().status == 200)
        #expect(others[0].closedByServer(within: 1))
        #expect(!first.closedByServer(within: 0.05))
    }

    /// A full listener still lets an address at its own limit replace the connection it has left idle longest: the
    /// newcomer does not add to the total. Every test client is 127.0.0.1, so here one address may hold them all.
    @Test func replacesAnIdleConnectionWhileFull() async throws {
        let l = try await TestListener(serving: MediaBridge(), connectionsPerClient: HTTPServer.maxConnections)
        var mine: [TestClient] = []
        for _ in 0..<HTTPServer.maxConnections {
            let c = try l.connect()
            try c.write(l.request("/info"))
            #expect(try c.reply().status == 404)
            mine.append(c)
        }
        // As in capsConnectionsPerClient, this can take a few tries.
        var next: TestClient?
        #expect(await waitUntil {
            guard let c = try? l.connect(), (try? c.write(l.request("/info"))) != nil, (try? c.reply().status) == 404 else { return false }
            next = c
            return true
        })
        #expect(next != nil && mine[0].closedByServer(within: 1))
        #expect(!mine.dropFirst().contains { $0.closedByServer(within: 0.01) })
        #expect(l.server.openConnections == HTTPServer.maxConnections)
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
