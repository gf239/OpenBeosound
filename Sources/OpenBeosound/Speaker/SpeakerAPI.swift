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
            (data, resp) = try await session.data(for: r)
        } catch let e as URLError {
            let msg: String
            switch e.code {
            case .timedOut:
                let shown = timeout == timeout.rounded() ? String(Int(timeout)) : String(format: "%.1f", timeout)
                msg = "no answer within \(shown) s"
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
