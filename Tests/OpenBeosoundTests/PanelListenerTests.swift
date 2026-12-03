import Foundation
import Testing
@testable import OpenBeosound

/// The panel listener over a real loopback socket: the session handshake the app's window performs,
/// the refusals a foreign page or a DNS-rebinding host gets, and every file `index.html` links to.
@Suite(.serialized) struct PanelListenerTests {
    typealias Listener = TestListener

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
        #expect(page.headers["content-security-policy"] == "script-src 'self'; object-src 'none'; base-uri 'none'")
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

    /// Whatever type a device gives its answer, the panel gets JSON or plain text: never a page, a script or an image.
    @Test func proxyLabelsEveryAnswerAsData() {
        for upstream in ["text/html", "text/html; charset=utf-8", "application/javascript", "text/javascript", "image/svg+xml",
                         "application/xhtml+xml", "", nil] as [String?] {
            #expect(PanelBridge.answerType(upstream) == "text/plain; charset=utf-8", "\(upstream ?? "none")")
        }
        for upstream in ["application/json", "application/json; charset=utf-8", "Application/JSON"] {
            #expect(PanelBridge.answerType(upstream) == "application/json", "\(upstream)")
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
    @Test func lanListenerServesOnlySoundFiles() async throws {
        #expect(HTTPServer(port: 0, loopbackOnly: false, handler: MediaBridge()).maxBodyBytes == 0)
        let l = try await Listener(serving: MediaBridge())
        #expect(try l.send("/static/beep-a.wav", method: "POST").status == 405)
        #expect(try l.send("/info").status == 404)
    }

    /// The only check between a request from any device on the network and the disk.
    @Test func servesOnlyPlainClipNames() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("obs-clips-\(UUID().uuidString)", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for name in ["x.wav", "x.txt", "x y.wav"] { try Data("RIFF".utf8).write(to: folder.appendingPathComponent(name)) }
        #expect(MediaKit.fileURL("x.wav", in: folder)?.lastPathComponent == "x.wav")
        #expect(MediaKit.fileURL("../x.wav", in: sub) == nil)
        #expect(MediaKit.fileURL("x.txt", in: folder) == nil)
        #expect(MediaKit.fileURL("x y.wav", in: folder) == nil)
        #expect(MediaKit.fileURL("sub/../x.wav", in: folder) == nil)
        #expect(MediaKit.fileURL("missing.wav", in: folder) == nil)
    }
}
