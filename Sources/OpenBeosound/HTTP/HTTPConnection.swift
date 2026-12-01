import Foundation
import Network

/// One accepted TCP connection: parses HTTP/1.1 requests, keeps the connection alive between them,
/// and can hand itself over to the WebSocket framing after an upgrade.
final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private weak var server: HTTPServer?
    private let queue: DispatchQueue
    private let lock = NSLock()

    private var buffer = Data()
    private var closed = false
    private var awaitingResponse = false
    private var parsing = false          // only one thread may walk the buffer at a time
    private var pending = false          // a pumpHTTP() call arrived while parsing was already claimed
    private var upgraded = false
    /// Bytes handed to the network whose sending has not finished. No further request is parsed while
    /// any are left, so a client that sends requests and never reads the answers holds one answer, not
    /// one for every request it sent.
    private var unsentBytes = 0
    /// The in-flight handler Task, so a disconnect actually stops long-running work (a subnet sweep, a
    /// proxied speaker call) instead of letting it run to completion for a client that already left.
    private var activeTask: Task<Void, Never>?

    // WebSocket state after an upgrade
    private var wsPeer: WebSocketPeer?
    private var wsOnText: ((String) -> Void)?

    private static let maxHeaderBytes = 64 * 1024
    private static let maxWebSocketBuffer = 4 * 1024 * 1024
    /// A client gets this long to send each complete request, counted from the previous answer; a
    /// connection that dribbles bytes, sends nothing or does not read its answer is closed instead of
    /// being held open forever. 20 s unless the server says otherwise.
    private let requestDeadline: TimeInterval
    private var requestsStarted = 0
    /// When the last answer was finished and all of it sent, in uptime nanoseconds; nil before the first.
    private var answeredAt: UInt64?

    var isClosed: Bool { lock.withLock { closed } }

    /// The client's address, without the interface suffix of a link-local one.
    let remote: String

    /// Since when the connection has waited for its client's next request, having answered the last one
    /// and sent all of it: the moment the last byte of that answer was sent. Nil while it reads, answers
    /// or sends, and before its first answer. Only such a connection is closed to make room for another
    /// of its address: one whose first request has not arrived may have it on the way, and the request
    /// deadline closes one that never sends.
    var idleSince: UInt64? {
        lock.withLock {
            guard !closed, !upgraded, !parsing, !awaitingResponse, unsentBytes == 0, buffer.isEmpty else { return nil }
            return answeredAt
        }
    }

    init(connection: NWConnection, server: HTTPServer, queue: DispatchQueue) {
        self.connection = connection
        self.server = server
        self.queue = queue
        self.requestDeadline = server.requestDeadline
        if case let .hostPort(host, _) = connection.endpoint {
            let s = "\(host)"
            remote = s.split(separator: "%").first.map(String.init) ?? s
        } else {
            remote = "?"
        }
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.shutdown()
            default: break
            }
        }
        connection.start(queue: queue)
        armDeadline()
        receive()
    }

    /// Closes the connection unless another request has started, or the connection was upgraded,
    /// by the time the deadline passes. Re-armed after every response.
    private func armDeadline() {
        let generation = lock.withLock { requestsStarted }
        queue.asyncAfter(deadline: .now() + requestDeadline) { [weak self] in
            guard let self else { return }
            let idle = self.lock.withLock { !self.upgraded && !self.awaitingResponse && self.requestsStarted == generation }
            if idle { self.shutdown() }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let limit = Self.maxHeaderBytes + (self.server?.maxBodyBytes ?? 0)
                let (isUpgraded, overflow) = self.lock.withLock { () -> (Bool, Bool) in
                    self.buffer.append(data)
                    let cap = self.upgraded ? Self.maxWebSocketBuffer : limit + Self.maxHeaderBytes
                    return (self.upgraded, self.buffer.count > cap)
                }
                // A client that keeps sending while its previous request is still being answered, or a
                // WebSocket message larger than the panel ever sends.
                if overflow { self.shutdown(); return }
                isUpgraded ? self.pumpWebSocket() : self.pumpHTTP()
            }
            if isComplete || error != nil { self.shutdown(); return }
            if !self.isClosed { self.receive() }
        }
    }

    // — HTTP ————————————————————————————————————————————————————

    private func pumpHTTP() {
        // A caller that loses the claim below (parsing already in progress on another thread) sets
        // `pending` and returns; if the winner's snapshot was taken before that caller's bytes arrived,
        // the winner would otherwise release its claim without ever re-checking the buffer, and a
        // complete request could sit unparsed until the client sent something else on the connection —
        // which, for a browser waiting on its own response, is never. Looping while `pending` was set
        // during the previous pass closes that gap.
        // An answer still being sent blocks the next request as an answer still being made does: the
        // send that finishes it calls this again (see sendRaw). After an upgrade the buffer holds
        // WebSocket frames, which are never read as a request.
        while true {
            let claimed = lock.withLock { () -> Bool in
                guard !closed, !upgraded, !awaitingResponse, unsentBytes == 0 else { return false }
                if parsing { pending = true; return false }
                parsing = true
                pending = false
                return true
            }
            guard claimed else { return }
            parseOnePass()
            let again = lock.withLock { () -> Bool in
                parsing = false
                if pending { pending = false; return true }
                return false
            }
            if !again { return }
        }
    }

    private func parseOnePass() {
        while true {
            guard !isClosed, !(lock.withLock { awaitingResponse }) else { return }
            let snapshot = lock.withLock { buffer }
            guard let headEnd = snapshot.range(of: Data("\r\n\r\n".utf8)) else {
                if snapshot.count > Self.maxHeaderBytes { fail(413, "headers too large") }
                return
            }
            let headData = snapshot[snapshot.startIndex..<headEnd.lowerBound]
            guard let headText = String(data: headData, encoding: .utf8) else { fail(400, "malformed headers"); return }
            var lines = headText.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else { fail(400, "empty request"); return }
            lines.removeFirst()

            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else { fail(400, "malformed request line"); return }
            let method = String(parts[0]).uppercased()
            let target = String(parts[1])

            var headers: [String: String] = [:]
            for line in lines where !line.isEmpty {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }

            // Chunked bodies are not implemented by this parser: forwarding one to a speaker with an
            // empty body (rather than rejecting it) would look like a successful write that never sent
            // the data the caller intended.
            if let te = headers["transfer-encoding"], te.lowercased().contains("chunked") {
                fail(411, "chunked request bodies are not supported")
                return
            }
            let contentLength: Int
            if let contentLengthText = headers["content-length"] {
                guard let parsed = Int(contentLengthText), parsed >= 0 else {
                    // A negative length would build an inverted range below and crash the app.
                    fail(400, "bad Content-Length")
                    return
                }
                contentLength = parsed
            } else {
                contentLength = 0
            }
            guard contentLength <= (server?.maxBodyBytes ?? 0) else { fail(413, "body too large"); return }
            if (method == "GET" || method == "HEAD") && contentLength > 0 { fail(400, "GET and HEAD take no body"); return }
            let bodyStart = headEnd.upperBound
            let available = snapshot.distance(from: bodyStart, to: snapshot.endIndex)
            guard available >= contentLength else { return }               // wait for the rest of the body
            let body = Data(snapshot[bodyStart..<snapshot.index(bodyStart, offsetBy: contentLength)])
            let consumed = snapshot.distance(from: snapshot.startIndex, to: bodyStart) + contentLength
            lock.withLock { buffer.removeFirst(consumed) }

            let (path, query) = Self.splitTarget(target)
            let request = HTTPRequest(method: method, path: path, query: query,
                                      headers: headers, body: body, remote: remote)

            if request.isWebSocketUpgrade {
                handleUpgrade(request)
                return
            }
            lock.withLock { awaitingResponse = true; requestsStarted += 1 }
            dispatch(request)
            return                                                          // the next request is parsed after this one answers
        }
    }

    private func dispatch(_ request: HTTPRequest) {
        guard let server else { fail(500, "the listener is gone"); return }
        let handler = server.handler
        let response = HTTPResponse(connection: self, request: request)
        let task = Task {
            await handler.handle(request, response)
            // A route that returned without answering would leave the browser waiting forever,
            // so the connection always ends with something the client can parse.
            if response.status == 0 { response.error(500, "the request was not answered") }
            // The data/json/text/error/file helpers finish the response themselves; finish only what is left.
            if !response.isFinished { response.finish() }
            server.onRequest?(request, response.status)
        }
        lock.withLock { activeTask = task }
    }

    /// Called by HTTPResponse when a response is complete: resume parsing whatever else arrived.
    func responseFinished() {
        lock.withLock {
            awaitingResponse = false
            answeredAt = DispatchTime.now().uptimeNanoseconds
        }
        if !upgraded {
            armDeadline()
            pumpHTTP()
        }
    }

    private static func splitTarget(_ target: String) -> (String, [String: String]) {
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(pieces.first ?? "")
        let path = rawPath.removingPercentEncoding ?? rawPath
        var query: [String: String] = [:]
        if pieces.count == 2 {
            for pair in pieces[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
                let value = kv.count == 2
                    ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1]))
                    : ""
                query[key] = value
            }
        }
        return (path, query)
    }

    private func fail(_ status: Int, _ message: String) {
        let body = Data(#"{"error":"\#(message)"}"#.utf8)
        let head = """
        HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r
        Content-Type: application/json\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \r

        """
        sendThenShutdown(Data(head.utf8) + body)
    }

    /// Sends the connection's last bytes and closes it once they have reached the socket. cancel()
    /// does not wait for a pending send, so closing right after queuing could drop them and leave
    /// the client with a bare connection reset.
    private func sendThenShutdown(_ data: Data) {
        guard !isClosed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.shutdown()
        })
    }

    // — WebSocket ————————————————————————————————————————————————

    private func handleUpgrade(_ request: HTTPRequest) {
        guard let peer = server?.handler.webSocketPeer(for: request), let key = request.headers["sec-websocket-key"] else {
            fail(404, "not found")
            return
        }
        let accept = WSFraming.acceptKey(for: key)
        let head = """
        HTTP/1.1 101 Switching Protocols\r
        Upgrade: websocket\r
        Connection: Upgrade\r
        Sec-WebSocket-Accept: \(accept)\r
        \r

        """
        sendRaw(Data(head.utf8))
        lock.withLock { upgraded = true; awaitingResponse = false; wsPeer = peer }
        peer.attach(self)
        if isClosed { peer.detach() }       // closed while attaching: shutdown() may have run before the peer had anything to release
        server?.onRequest?(request, 101)
        pumpWebSocket()
    }

    private func pumpWebSocket() {
        while true {
            let snapshot = lock.withLock { buffer }
            guard !snapshot.isEmpty else { return }
            let (frames, consumed) = WSFraming.decode(snapshot)
            if consumed > 0 { lock.withLock { buffer.removeFirst(min(consumed, buffer.count)) } }
            guard !frames.isEmpty else { return }
            for frame in frames {
                switch frame {
                case .text(let s): lock.withLock { wsOnText }?(s)
                case .binary: break                                        // the panel never sends binary
                case .ping(let payload): send(.pong(payload))
                case .pong: break
                case .close:
                    sendThenShutdown(WSFraming.encode(frame))
                    return
                }
            }
            if consumed == 0 { return }
        }
    }

    // — shared ————————————————————————————————————————————————————

    func sendRaw(_ data: Data) {
        guard !isClosed else { return }
        let count = data.count
        lock.withLock { unsentBytes += count }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil { self.shutdown(); return }
            // The last of an answer reached the network: a request that arrived meanwhile is parsed now. The
            // connection is idle from here, not from when the answer was handed over, as its client may read it last.
            let resume = self.lock.withLock { () -> Bool in
                self.unsentBytes -= count
                guard self.unsentBytes == 0, !self.upgraded else { return false }
                if !self.awaitingResponse, self.answeredAt != nil {
                    self.answeredAt = DispatchTime.now().uptimeNanoseconds
                }
                return true
            }
            if resume { self.pumpHTTP() }
        })
    }

    private func shutdown() {
        let wasClosed = lock.withLock { () -> Bool in
            let was = closed
            closed = true
            return was
        }
        guard !wasClosed else { return }
        connection.cancel()
        lock.withLock { activeTask }?.cancel()
        let peer = lock.withLock { () -> WebSocketPeer? in
            let p = wsPeer
            wsPeer = nil
            wsOnText = nil
            return p
        }
        peer?.detach()
        server?.remove(self)
    }

    func cancel() { shutdown() }
}

extension HTTPConnection: WebSocketChannel {
    // Locked in both directions: SpeakerSocket sets/clears this from its own queue, pumpWebSocket()
    // reads it from the connection's queue, and shutdown() clears it from whichever thread the
    // NWConnection state update lands on — an unsynchronised optional-closure assignment across those
    // threads is a data race even when, in practice, nothing ever reads a half-written value.
    var onText: ((String) -> Void)? {
        get { lock.withLock { wsOnText } }
        set { lock.withLock { wsOnText = newValue } }
    }
    func send(_ frame: WSFrame) { sendRaw(WSFraming.encode(frame)) }
    func close(code: UInt16, reason: String) {
        sendThenShutdown(WSFraming.encode(.close(code: code, reason: reason)))
    }
}
