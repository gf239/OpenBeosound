import Foundation
import Testing
@testable import OpenBeosound

/// The panel listener over a real loopback socket: the session handshake the app's window performs,
/// the refusals a foreign page or a DNS-rebinding host gets, and every file `index.html` links to.
/// Requests are written by hand because URLSession does not let a caller choose the Host header.
@Suite(.serialized) struct PanelListenerTests {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
        var text: String { String(decoding: body, as: UTF8.self) }
    }

    static let webRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("web")

    final class Listener {
        let server: HTTPServer
        let auth: PanelAuth
        let port: UInt16
        var host: String { "127.0.0.1:\(port)" }
        var cookie: String { "\(PanelAuth.cookieName)=\(auth.secret)" }

        init() async throws {
            let bridge = PanelBridge(webRoot: PanelListenerTests.webRoot)
            server = HTTPServer(port: 0, loopbackOnly: true, handler: bridge)
            port = try await server.start()
            bridge.auth.port = port
            auth = bridge.auth
        }

        /// A loopback listener with another handler, for example the test-sound listener's.
        init(serving handler: HTTPHandling) async throws {
            server = HTTPServer(port: 0, loopbackOnly: true, handler: handler)
            port = try await server.start()
            auth = PanelAuth()
        }

        deinit { server.stop() }

        /// One request on a fresh connection; reads the head and a Content-Length body. With `complete`
        /// false, the head goes without the blank line that ends it.
        func send(_ path: String, method: String = "GET", headers: [String: String] = [:], complete: Bool = true) throws -> Reply {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }

            var head = "\(method) \(path) HTTP/1.1\r\n"
            var all = ["Host": host]
            all.merge(headers) { _, new in new }
            for (k, v) in all where !v.isEmpty { head += "\(k): \(v)\r\n" }
            if complete { head += "\r\n" }
            let out = Array(head.utf8)
            guard Darwin.send(fd, out, out.count, 0) == out.count else { throw POSIXError(.EIO) }

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            let separator = Data("\r\n\r\n".utf8)
            func more() throws {
                let n = recv(fd, &chunk, chunk.count, 0)
                guard n > 0 else { throw POSIXError(.ETIMEDOUT) }
                buffer.append(contentsOf: chunk[0..<n])
            }
            while buffer.range(of: separator) == nil { try more() }
            let end = buffer.range(of: separator)!
            let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let status = Int(lines[0].split(separator: " ")[1]) ?? 0
            var fields: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                fields[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            var body = Data(buffer[end.upperBound...])
            if status != 101, method != "HEAD", let length = Int(fields["content-length"] ?? "") {
                while body.count < length { try more(); body = Data(buffer[end.upperBound...]) }
            }
            return Reply(status: status, headers: fields, body: body)
        }
    }

    @Test func sessionHandshake() async throws {
        let l = try await Listener()
        #expect(try l.send("/").status == 403)
        #expect(try l.send("/session?t=wrong").status == 403)

        let start = try l.send("/session?t=\(l.auth.secret)")
        #expect(start.status == 303)
        #expect(start.headers["location"] == "/")
        let cookie = start.headers["set-cookie"] ?? ""
        #expect(cookie.hasPrefix(l.cookie + ";"))
        #expect(cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict"))

        let page = try l.send("/", headers: ["Cookie": l.cookie])
        #expect(page.status == 200)
        #expect(page.headers["content-type"]?.hasPrefix("text/html") == true)
        #expect(page.headers["x-content-type-options"] == "nosniff")
        #expect(!page.text.contains("__VERSION__") && !page.text.contains("__BUILD__"))
    }

    @Test func refusesForeignHostsAndOrigins() async throws {
        let l = try await Listener()
        let evilHost = try l.send("/", headers: ["Cookie": l.cookie, "Host": "rebind.example:\(l.port)"])
        #expect(evilHost.status == 403)
        let evilOrigin = try l.send("/", headers: ["Cookie": l.cookie, "Origin": "http://example.com"])
        #expect(evilOrigin.status == 403)
        let evilSession = try l.send("/session?t=\(l.auth.secret)", headers: ["Origin": "http://example.com"])
        #expect(evilSession.status == 403)
        let samePanel = try l.send("/", headers: ["Cookie": l.cookie, "Origin": "http://127.0.0.1:\(l.port)"])
        #expect(samePanel.status == 200)
    }

    @Test func servesEveryFileThePageLinks() async throws {
        let l = try await Listener()
        let html = try l.send("/", headers: ["Cookie": l.cookie]).text
        func matches(_ pattern: String, in text: String) throws -> [String] {
            let re = try NSRegularExpression(pattern: pattern)
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        var links = try matches(##"(?:href|src)="(/[^"#?]+)""##, in: html)
        #expect(links.contains { $0.hasSuffix(".css") })
        #expect(links.contains { $0.hasSuffix(".js") })
        var checked: Set<String> = []
        while let link = links.popLast() {
            guard checked.insert(link).inserted else { continue }
            let reply = try l.send(link, headers: ["Cookie": l.cookie])
            #expect(reply.status == 200, "\(link)")
            #expect(!reply.body.isEmpty, "\(link)")
            if link.hasSuffix(".js") { #expect(reply.headers["content-type"]?.hasPrefix("text/javascript") == true) }
            if link.hasSuffix(".css") {
                #expect(reply.headers["content-type"]?.hasPrefix("text/css") == true)
                links += try matches(#"url\((/[^)'"]+)\)"#, in: reply.text)   // the fonts
            }
        }
        #expect(checked.contains { $0.hasPrefix("/fonts/") })
        // The same files without the session are refused.
        for link in checked { #expect(try l.send(link).status == 403, "\(link)") }
    }

    @Test func refusesPathsOutsideThePanel() async throws {
        let l = try await Listener()
        for path in ["/css/../index.html", "/js/.hidden.js", "/js/", "/css/panel.exe", "/fonts/%2e%2e/index.html",
                     "/css/../../scripts/check-web.js"] {
            #expect(try l.send(path, headers: ["Cookie": l.cookie]).status == 404, "\(path)")
        }
    }

    @Test func proxyReachesOnlySpeakerAddresses() async throws {
        let l = try await Listener()
        for base in ["8.8.8.8", "127.0.0.1", "localhost", "192.168.1.20.example.com", "192.168.1.20:22"] {
            let reply = try l.send("/p/\(base)/api/v1/state", headers: ["Cookie": l.cookie])
            #expect(reply.status == 400, "\(base)")
        }
    }

    @Test func proxyRefusesOtherMethods() async throws {
        let l = try await Listener()
        let patch = try l.send("/p/192.168.1.20/api/v1/state", method: "PATCH", headers: ["Cookie": l.cookie])
        #expect(patch.status == 405)
    }

    @Test func webSocketNeedsTheSessionAndASpeakerAddress() async throws {
        let l = try await Listener()
        let upgrade = ["Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Version": "13",
                       "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ=="]
        #expect(try l.send("/ws/192.168.1.20", headers: upgrade).status != 101)
        var foreign = upgrade
        foreign["Cookie"] = l.cookie
        foreign["Origin"] = "http://example.com"
        #expect(try l.send("/ws/192.168.1.20", headers: foreign).status != 101)
        var publicTarget = upgrade
        publicTarget["Cookie"] = l.cookie
        #expect(try l.send("/ws/8.8.8.8", headers: publicTarget).status != 101)
    }

    @Test func refusesOversizedRequests() async throws {
        let l = try await Listener()
        // Refused from its Content-Length alone: the body is never sent.
        let body = try l.send("/say", method: "POST", headers: ["Cookie": l.cookie, "Content-Length": "8388609"])
        #expect(body.status == 413)
        // A head that has not ended after 64 KiB.
        let padding = String(repeating: "a", count: 70_000)
        let head = try l.send("/", headers: ["Cookie": l.cookie, "X-Padding": padding], complete: false)
        #expect(head.status == 413)
    }

    /// The LAN listener's handler, here behind a loopback listener: GET and HEAD of /static/ only, and no
    /// request bodies.
    @Test func lanListenerServesOnlyTestSounds() async throws {
        #expect(HTTPServer(port: 0, loopbackOnly: false, handler: MediaBridge()).maxBodyBytes == 0)
        let l = try await Listener(serving: MediaBridge())
        #expect(try l.send("/static/beep-a.wav", method: "POST").status == 405)
        #expect(try l.send("/info").status == 404)
    }
}
