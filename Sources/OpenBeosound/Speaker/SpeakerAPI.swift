import Foundation

/// A failed speaker call, carrying what the speaker actually said so the UI can show it verbatim.
struct APIError: LocalizedError {
    let method: String, path: String, status: Int, message: String
    var errorDescription: String? {
        status == 0 ? "\(method) \(path) — \(message)" : "\(method) \(path) → \(status) \(message)"
    }
}

/// Talks to a speaker over plain HTTP. `base` is either an IP ("192.168.1.20") or a proxied
/// secondary ("192.168.1.20/proxy/12345678"): after pairing, the secondary leaves the home Wi-Fi
/// and is only reachable through the primary.
enum SpeakerAPI {
    /// Timeouts are per call, so a 3 s health check and a 30 s calibration can share one session.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 6
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// A speaker answers directly. A redirect could only send a request somewhere else, so none is followed.
    /// The notification socket's session uses it too.
    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// The largest answer read from a device. A speaker answers each route with one JSON document, lists
    /// such as the remote menu or a measured response included; this leaves them ample room and bounds
    /// what a device can make the app hold. The panel listener takes request bodies of the same size.
    static let maxAnswerBytes = 8 * 1024 * 1024

    /// Sends `request` and reads the whole answer: at most `maxAnswerBytes`, all of it within `timeout`
    /// of the start. The request's own timeout only limits how long a device may stay silent, so a
    /// device that sends a byte now and then, or sends without end, would otherwise hold the call and
    /// a growing buffer for good. Too large throws `URLError(.dataLengthExceedsMaximum)`, too slow
    /// `URLError(.timedOut)` and a cancelled task `URLError(.cancelled)`. Follows no redirect.
    /// `answerBegun` tells a timeout after part of the answer arrived from one with none.
    static func fetch(_ request: URLRequest, timeout: TimeInterval,
                      session: URLSession = SpeakerAPI.session) async throws -> (Data, URLResponse) {
        let reader = AnswerReader(limit: maxAnswerBytes)
        let task = session.dataTask(with: request)
        task.delegate = reader
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reader.start(task, within: timeout, continuation)
            }
        } onCancel: {
            reader.cancel(task)
        }
    }

    /// Marks the `URLError(.timedOut)` of a call whose answer had begun to arrive.
    private static let answerBegunKey = "OpenBeosoundAnswerBegun"

    /// Whether a call that ran out of time had received part of its answer. URLSession hands over the head
    /// of an answer only with the first bytes of its body, so a head alone counts as no answer.
    static func answerBegun(_ error: URLError) -> Bool {
        (error as NSError).userInfo[answerBegunKey] as? Bool == true
    }

    /// Collects one answer for `fetch`, and stops the transfer once it is too large or too late.
    private final class AnswerReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var body = Data()
        private var failure: URLError?
        private var cancelled = false
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        /// Ends the call at its deadline. Strict, with a small leeway: the system may defer an ordinary
        /// timer by a tenth of its interval, 1.5 s on a 15 s call.
        private var timer: DispatchSourceTimer?

        init(limit: Int) { self.limit = limit }

        func start(_ task: URLSessionDataTask, within timeout: TimeInterval,
                   _ continuation: CheckedContinuation<(Data, URLResponse), Error>) {
            // A call cancelled before this point ends here: its transfer may report the cancellation
            // before anything waits for it, which would leave the call waiting for good.
            let begin = lock.withLock { () -> Bool in
                guard !cancelled else { return false }
                self.continuation = continuation
                return true
            }
            guard begin else {
                // Worded as URLSession words its own, for the log.
                continuation.resume(throwing: URLError(.cancelled, userInfo: [NSLocalizedDescriptionKey: "cancelled"]))
                return
            }
            let deadline = DispatchSource.makeTimerSource(flags: .strict, queue: .global())
            deadline.schedule(deadline: .now() + timeout, leeway: .milliseconds(10))
            deadline.setEventHandler { [weak self, weak task] in
                self?.stop(task, .timedOut)
            }
            lock.withLock { timer = deadline }
            deadline.activate()
            task.resume()
        }

        /// The caller's task was cancelled: the transfer ends, or never begins.
        func cancel(_ task: URLSessionTask) {
            lock.withLock { cancelled = true }
            task.cancel()
        }

        /// The first reason wins; the transfer ends with it once the task reports back.
        private func stop(_ task: URLSessionTask?, _ code: URLError.Code) {
            let first = lock.withLock { () -> Bool in
                guard failure == nil, continuation != nil else { return false }
                failure = URLError(code)
                return true
            }
            if first { task?.cancel() }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let tooLarge = lock.withLock { () -> Bool in
                guard failure == nil else { return false }
                body.append(data)
                return body.count > limit
            }
            if tooLarge { stop(dataTask, .dataLengthExceedsMaximum) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.withLock { timer }?.cancel()                 // nothing is left for the deadline to stop
            let (continuation, result) = lock.withLock { () -> (CheckedContinuation<(Data, URLResponse), Error>?, Result<(Data, URLResponse), Error>) in
                let waiting = self.continuation
                self.continuation = nil
                if let failure { return (waiting, .failure(marked(failure))) }
                if let error { return (waiting, .failure(marked(error))) }
                guard let response = task.response else { return (waiting, .failure(URLError(.badServerResponse))) }
                return (waiting, .success((body, response)))
            }
            continuation?.resume(with: result)
        }

        /// A timeout, this reader's or the request's own, after part of the answer arrived is marked:
        /// "no answer" would be wrong for it. Called with the lock held.
        private func marked(_ error: Error) -> Error {
            guard let timedOut = error as? URLError, timedOut.code == .timedOut, !body.isEmpty else { return error }
            var info = (timedOut as NSError).userInfo
            info[SpeakerAPI.answerBegunKey] = true
            return URLError(.timedOut, userInfo: info)
        }

        // As in the session's own delegate, so this holds whichever of the two delegates is asked.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Accepts "a.b.c.d" and "a.b.c.d/proxy/<serial>", where a.b.c.d is a private or link-local IPv4
    /// address: the only places a speaker can be. The panel listener relays requests to these addresses,
    /// so it must never reach loopback, the internet, or a name that DNS could point anywhere. The Mac's
    /// own LAN address is private, so it is accepted.
    static func validate(base: String) -> Bool {
        let parts = base.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let host = parts.first, isSpeakerAddress(host) else { return false }
        guard parts.count == 1 || (parts.count == 3 && parts[1] == "proxy") else { return false }
        if parts.count == 3 {
            let serial = parts[2]
            guard !serial.isEmpty, serial.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return false }
        }
        return true
    }

    /// Strict dotted-quad parsing (no "+1", no leading zeros read as octal), private and link-local ranges only.
    static func isSpeakerAddress(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        var v: [Int] = []
        for o in octets {
            guard !o.isEmpty, o.count <= 3, o.allSatisfy(\.isASCII), o.allSatisfy(\.isNumber),
                  o == "0" || !o.hasPrefix("0"), let n = Int(o), n <= 255 else { return false }
            v.append(n)
        }
        switch (v[0], v[1]) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, 16...31):                  return true
        default:                              return false
        }
    }

    static func host(of base: String) -> String { String(base.split(separator: "/").first ?? "") }

    static func url(base: String, path: String) -> URL? {
        guard validate(base: base) else { return nil }
        let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let route = p.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        // Only plain path segments: nothing that could climb out of /api/v1/ once a client normalises it.
        guard !route.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." }),
              !route.contains("\\"), !route.lowercased().contains("%2e"), !route.lowercased().contains("%2f"),
              !route.lowercased().contains("%5c") else { return nil }
        return URL(string: "http://\(base)/api/v1/\(p)")
    }

    /// One call. Throws `APIError` for transport failures, timeouts and non-2xx answers,
    /// pulling the message out of the speaker's error JSON when there is one.
    @discardableResult
    static func send(base: String, method: String, path: String,
                     body: Data? = nil, timeout: TimeInterval = 15) async throws -> Data {
        guard validate(base: base) else {
            throw APIError(method: method, path: path, status: 0, message: "bad speaker address “\(base)”")
        }
        guard let u = url(base: base, path: path) else {
            throw APIError(method: method, path: path, status: 0, message: "bad request path “\(path)”")
        }
        #if DEBUG
        if UICheck.refuse(method, base, path) {
            throw APIError(method: method, path: path, status: 0, message: "refused: the UI check is read-only")
        }
        #endif
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await fetch(r, timeout: timeout)
        } catch let e as URLError {
            let msg: String
            switch e.code {
            case .timedOut:
                msg = timeoutText(e, after: timeout)
            case .dataLengthExceedsMaximum:
                msg = "the answer is larger than \(maxAnswerBytes / 1_048_576) MB"
            case .notConnectedToInternet where Scanner.lanIP() != nil:
                // A speaker is on the LAN, so "offline" here is macOS refusing local network access to
                // this app — unless a speaker has already answered, in which case it is just that call.
                // (Guarded on having a LAN address at all: the same URLError code is also what URLSession
                // returns when there is no network, for example Wi-Fi still associating at login — that
                // is not a permission problem and must not send the user to System Settings for nothing.)
                LocalNetwork.markBlocked()
                msg = LocalNetwork.isBlocked ? LocalNetwork.explanation : e.localizedDescription
            case .notConnectedToInternet:
                msg = "this Mac has no network connection"
            default:
                msg = e.localizedDescription
            }
            throw APIError(method: method, path: path, status: 0, message: msg)
        }
        LocalNetwork.markWorking()
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let text = errorText(data)
            throw APIError(method: method, path: path, status: code, message: text.isEmpty ? "HTTP \(code)" : text)
        }
        return data
    }

    /// What `send` and the proxy's log say of a call that ran out of time: whether the speaker had begun to answer.
    static func timeoutText(_ error: URLError, after timeout: TimeInterval) -> String {
        let shown = timeout == timeout.rounded() ? String(Int(timeout)) : String(format: "%.1f", timeout)
        return answerBegun(error) ? "the answer was not complete within \(shown) s" : "no answer within \(shown) s"
    }

    /// The Mozart API reports failures as {"errorMessage": "..."}; some routes use message/error.
    static func errorText(_ data: Data) -> String {
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for k in ["errorMessage", "message", "error"] {
                if let s = o[k] as? String, !s.isEmpty { return s }
            }
        }
        let s = String(data: data, encoding: .utf8) ?? ""
        return String(s.prefix(160))
    }

    /// The decoded JSON value, or nil when the body is empty (204). A non-empty body that fails to
    /// parse throws: returning nil would hide a proxy error page or a truncated reply behind the
    /// ordinary "no value" path.
    static func json(base: String, path: String, timeout: TimeInterval = 15) async throws -> Any? {
        let d = try await send(base: base, method: "GET", path: path, timeout: timeout)
        guard !d.isEmpty else { return nil }
        do {
            return try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
        } catch {
            throw APIError(method: "GET", path: path, status: 0,
                            message: "reply is not JSON: \(String(decoding: d.prefix(120), as: UTF8.self))")
        }
    }
}
