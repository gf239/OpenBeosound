import Foundation
@testable import OpenBeosound

/// A listener on a free loopback port, serving the panel or another handler, for tests that talk to it over
/// real sockets. Requests are written by hand because URLSession does not let a caller choose the Host
/// header, keep a connection open without a request or leave an answer unread.
final class TestListener {
    static let webRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("web")

    let server: HTTPServer
    let auth: PanelAuth
    let port: UInt16
    var host: String { "127.0.0.1:\(port)" }
    var cookie: String { "\(PanelAuth.cookieName)=\(auth.secret)" }

    /// The panel listener.
    init() async throws {
        let bridge = PanelBridge(webRoot: Self.webRoot)
        server = HTTPServer(port: 0, loopbackOnly: true, handler: bridge)
        port = try await server.start()
        bridge.auth.port = port
        auth = bridge.auth
    }

    /// A loopback listener with another handler, for example the test-sound listener's.
    init(serving handler: HTTPHandling, connectionsPerClient: Int? = nil, requestDeadline: TimeInterval = 20) async throws {
        server = HTTPServer(port: 0, loopbackOnly: true, handler: handler,
                            connectionsPerClient: connectionsPerClient, requestDeadline: requestDeadline)
        port = try await server.start()
        auth = PanelAuth()
    }

    deinit { server.stop() }

    func url(_ path: String) -> URL { URL(string: "http://\(host)\(path)")! }

    func connect(receiveBuffer: Int32? = nil) throws -> TestClient {
        try TestClient(port: port, receiveBuffer: receiveBuffer)
    }

    /// A request head with this listener's Host. With `complete` false, the blank line that ends it is left out.
    func request(_ path: String, method: String = "GET", headers: [String: String] = [:], complete: Bool = true) -> String {
        var head = "\(method) \(path) HTTP/1.1\r\n"
        var all = ["Host": host]
        all.merge(headers) { _, new in new }
        for (k, v) in all where !v.isEmpty { head += "\(k): \(v)\r\n" }
        if complete { head += "\r\n" }
        return head
    }

    /// One request on a fresh connection, and its answer.
    func send(_ path: String, method: String = "GET", headers: [String: String] = [:], complete: Bool = true) throws -> TestClient.Reply {
        let client = try connect()
        try client.write(request(path, method: method, headers: headers, complete: complete))
        return try client.reply(method: method)
    }
}

/// One TCP connection to 127.0.0.1. Reads block for at most 5 s.
final class TestClient {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
        var text: String { String(decoding: body, as: UTF8.self) }
    }

    private let fd: Int32
    private var buffer = Data()
    private var chunk = [UInt8](repeating: 0, count: 65536)

    /// `receiveBuffer` sets the socket's receive buffer before it connects, so a test can keep an answer
    /// from fitting into what the system buffers for a client that does not read.
    init(port: UInt16, receiveBuffer: Int32? = nil) throws {
        fd = try Self.connect(port: port, receiveBuffer: receiveBuffer)
        wait(5)
    }

    deinit { close(fd) }

    /// A socket connected to the port, or an error with no socket left open. Done before `fd` is set: an
    /// initialiser that throws once every property is set still runs `deinit`, which would close it again.
    private static func connect(port: UInt16, receiveBuffer: Int32?) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))   // a write to a closed connection fails instead of ending the tests
        if var size = receiveBuffer { setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size)) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { close(fd); throw POSIXError(.ECONNREFUSED) }
        return fd
    }

    private func wait(_ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    func write(_ text: String) throws {
        let out = Array(text.utf8)
        guard Darwin.send(fd, out, out.count, 0) == out.count else { throw POSIXError(.EPIPE) }
    }

    /// Reads more of the connection: ETIMEDOUT when nothing arrives in time, ECONNRESET when the listener closed it.
    private func more() throws {
        let n = recv(fd, &chunk, chunk.count, 0)
        if n > 0 { buffer.append(contentsOf: chunk[0..<n]); return }
        if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { throw POSIXError(.ETIMEDOUT) }
        throw POSIXError(.ECONNRESET)
    }

    /// The next answer on the connection: its head and, by its Content-Length, its body. Answers that arrive
    /// one after another on the same connection are read one at a time.
    func reply(method: String = "GET") throws -> Reply {
        let separator = Data("\r\n\r\n".utf8)
        var end = buffer.range(of: separator)
        while end == nil { try more(); end = buffer.range(of: separator) }
        let headEnd = end!
        let lines = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = Int(lines[0].split(separator: " ")[1]) ?? 0
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let bodyStart = buffer.distance(from: buffer.startIndex, to: headEnd.upperBound)
        guard status != 101, method != "HEAD", let length = Int(fields["content-length"] ?? "") else {
            let body = Data(buffer.dropFirst(bodyStart))
            buffer = Data()
            return Reply(status: status, headers: fields, body: body)
        }
        while buffer.count - bodyStart < length { try more() }
        let body = Data(buffer.dropFirst(bodyStart).prefix(length))
        buffer = Data(buffer.dropFirst(bodyStart + length))
        return Reply(status: status, headers: fields, body: body)
    }

    /// True when the listener closes the connection within `seconds`; false when it is still open then.
    /// Whatever arrives meanwhile is read and dropped.
    func closedByServer(within seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        defer { wait(5) }
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return false }
            wait(max(0.01, left))
            let n = recv(fd, &chunk, chunk.count, 0)
            if n == 0 { return true }
            if n < 0 { return !(errno == EAGAIN || errno == EWOULDBLOCK) }
        }
    }

    /// Sends `request` and expects the listener to close the connection rather than answer it.
    func isRefused(_ request: String, within seconds: Double = 2) -> Bool {
        (try? write(request)) == nil || closedByServer(within: seconds)
    }
}
