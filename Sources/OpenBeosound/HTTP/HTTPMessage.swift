import AppKit
import Foundation

/// One parsed request. Header keys are lowercased so callers never have to guess the casing.
struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
    let remote: String

    var isWebSocketUpgrade: Bool {
        headers["upgrade"]?.lowercased() == "websocket"
            && (headers["connection"]?.lowercased().contains("upgrade") ?? false)
    }
}

/// The browser side of an accepted WebSocket. `SpeakerSocket` drives exactly these three members.
protocol WebSocketChannel: AnyObject {
    var onText: ((String) -> Void)? { get set }
    func send(_ frame: WSFrame)
    func close(code: UInt16, reason: String)
}

/// Writes one response. Safe to call from any queue; every call after `finish()` is ignored.
final class HTTPResponse: @unchecked Sendable {
    private weak var connection: HTTPConnection?
    private let head: Bool                 // a HEAD request: send the headers, never the body
    private let rangeHeader: String?
    private let lock = NSLock()
    private var sentHead = false
    private var chunked = false
    private var done = false
    private(set) var status = 0

    init(connection: HTTPConnection, request: HTTPRequest) {
        self.connection = connection
        self.head = request.method == "HEAD"
        self.rangeHeader = request.headers["range"]
    }

    /// True once the peer went away. Long-running work (a subnet sweep streaming NDJSON) must poll this.
    var isCancelled: Bool { connection?.isClosed ?? true }

    /// True once finish() has run, so dispatch() never finishes a response twice (a second finish would
    /// let the connection start on the next request while this one is still being sent).
    var isFinished: Bool { lock.withLock { done } }

    /// `contentLength` nil means the body is streamed with chunked transfer encoding.
    func head(_ status: Int, contentType: String, contentLength: Int?, extraHeaders: [String: String] = [:]) {
        lock.lock()
        guard !sentHead, !done else { lock.unlock(); return }
        sentHead = true
        chunked = contentLength == nil
        self.status = status
        lock.unlock()

        var lines = ["HTTP/1.1 \(status) \(Self.reason(status))"]
        lines.append("Content-Type: \(contentType)")
        if let contentLength {
            lines.append("Content-Length: \(contentLength)")
        } else {
            lines.append("Transfer-Encoding: chunked")
        }
        lines.append("Cache-Control: no-store")
        lines.append("X-Content-Type-Options: nosniff")
        lines.append("Referrer-Policy: no-referrer")
        lines.append("Connection: keep-alive")
        for (k, v) in extraHeaders { lines.append("\(k): \(v)") }
        connection?.sendRaw(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
    }

    func write(_ data: Data) {
        lock.lock()
        let streaming = chunked, finished = done, started = sentHead
        lock.unlock()
        guard started, !finished, !head, !data.isEmpty else { return }
        if streaming {
            var out = Data(String(format: "%llx\r\n", UInt64(data.count)).utf8)
            out.append(data)
            out.append(Data("\r\n".utf8))
            connection?.sendRaw(out)
        } else {
            connection?.sendRaw(data)
        }
    }

    func finish() {
        lock.lock()
        guard !done, sentHead else { done = true; lock.unlock(); connection?.responseFinished(); return }
        done = true
        let streaming = chunked
        lock.unlock()
        if streaming && !head { connection?.sendRaw(Data("0\r\n\r\n".utf8)) }
        connection?.responseFinished()
    }

    // — convenience —————————————————————————————————————————————

    func data(_ status: Int, _ body: Data, contentType: String, extraHeaders: [String: String] = [:]) {
        head(status, contentType: contentType, contentLength: body.count, extraHeaders: extraHeaders)
        write(body)
        finish()
    }

    func text(_ status: Int, _ body: String, contentType: String = "text/plain; charset=utf-8") {
        data(status, Data(body.utf8), contentType: contentType)
    }

    func json(_ status: Int, _ object: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]))
            ?? Data(#"{"error":"could not encode the answer"}"#.utf8)
        data(status, body, contentType: "application/json")
    }

    func error(_ status: Int, _ message: String) { json(status, ["error": message]) }

    /// Serves a file, honouring a single `Range: bytes=a-b` because embedded players probe files that way.
    /// Multi-range requests get the whole file, which is a legal answer.
    func file(_ url: URL, contentType: String) {
        guard let all = try? Data(contentsOf: url) else {
            error(404, "not found")
            return
        }
        guard let raw = rangeHeader, raw.lowercased().hasPrefix("bytes="), !raw.contains(",") else {
            head(200, contentType: contentType, contentLength: all.count, extraHeaders: ["Accept-Ranges": "bytes"])
            write(all)
            finish()
            return
        }
        let spec = raw.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let total = all.count
        var start = 0, end = total - 1
        if spec.count == 2, spec[0].isEmpty, let last = Int(spec[1]) {          // "bytes=-500": the tail
            start = max(0, total - last)
        } else if let from = Int(spec.first ?? "") {
            start = from
            if spec.count == 2, let to = Int(spec[1]) { end = min(to, total - 1) }
        }
        guard start <= end, start < total else {
            head(416, contentType: contentType, contentLength: 0, extraHeaders: ["Content-Range": "bytes */\(total)"])
            finish()
            return
        }
        let slice = all.subdata(in: start..<(end + 1))
        head(206, contentType: contentType, contentLength: slice.count,
             extraHeaders: ["Content-Range": "bytes \(start)-\(end)/\(total)", "Accept-Ranges": "bytes"])
        write(slice)
        finish()
    }

    static func reason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 101: return "Switching Protocols"
        case 201: return "Created"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 303: return "See Other"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 416: return "Range Not Satisfiable"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 502: return "Bad Gateway"
        case 504: return "Gateway Timeout"
        // The proxy passes a speaker's status code straight through (e.g. 201/202 on some routes),
        // so anything not spelled out above still gets a real reason phrase instead of "Status".
        default:  return HTTPURLResponse.localizedString(forStatusCode: code).capitalized
        }
    }
}

protocol HTTPHandling: AnyObject {
    func handle(_ req: HTTPRequest, _ res: HTTPResponse) async
    /// Return a peer to bridge when this request is a WebSocket upgrade the handler accepts.
    func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer?
}
