import AppKit
import Foundation

/// Serves the panel (the bundled `web/` folder) and the API it calls, on 127.0.0.1 only.
final class PanelBridge: HTTPHandling, @unchecked Sendable {
    private let webRoot: URL
    private let lock = NSLock()
    private var _mediaBase: String?
    private var _mediaListenerUp = false
    /// Addresses the panel is polling that stopped answering. One line when an address fails, one
    /// when it is back — a health check every five seconds must not write a log line every five seconds.
    private var failing: Set<String> = []

    var mediaBase: String? {
        get { lock.withLock { _mediaBase } }
        set { lock.withLock { _mediaBase = newValue } }
    }
    var mediaListenerUp: Bool {
        get { lock.withLock { _mediaListenerUp } }
        set { lock.withLock { _mediaListenerUp = newValue } }
    }

    let auth: PanelAuth

    init(webRoot: URL, auth: PanelAuth = PanelAuth()) {
        self.webRoot = webRoot
        self.auth = auth
    }

    /// Safe to re-encode a single query value with: keeps "-_.~" (RFC 3986 unreserved) unescaped, but
    /// still escapes "&", "=" and "+" so a value that happens to contain one cannot be mistaken for a
    /// second parameter, an unterminated one, or a literal space once it reaches the far end.
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+")
        return set
    }()

    func webSocketPeer(for req: HTTPRequest) -> WebSocketPeer? {
        guard req.path.hasPrefix("/ws/"), auth.isAuthorized(req) else { return nil }
        let ip = String(req.path.dropFirst("/ws/".count))
        guard SpeakerAPI.validate(base: ip), !ip.contains("/") else { return nil }
        return SpeakerSocket(ip: ip)
    }

    func handle(_ req: HTTPRequest, _ res: HTTPResponse) async {
        if req.path == "/session" {
            auth.startSession(req, res)
            return
        }
        guard auth.isAuthorized(req) else {
            res.text(403, "Open the panel from the OpenBeosound menu.")
            return
        }
        switch true {
        case req.path == "/" || req.path == "/index.html":
            serveIndex(res)
        case req.path == "/info":
            res.json(200, await Blocking.run { self.info() })
        case req.path == "/say":
            await handleSay(req, res)
        case req.path == "/scan" || req.path == "/scan/stream":
            await handleScan(req, res, streaming: req.path.hasSuffix("/stream"))
        case req.path == "/media/recent":
            let since = Double(req.query["since"] ?? "0") ?? 0
            let items = MediaLog.shared.since(since).map {
                ["t": $0.t, "remote": $0.remote, "path": $0.path, "status": $0.status] as [String: Any]
            }
            res.json(200, ["items": items, "now": Date().timeIntervalSince1970 * 1000])
        case req.path.hasPrefix("/static/"):
            serveStatic(req, res)
        case req.path.hasPrefix("/css/") || req.path.hasPrefix("/js/")
            || req.path.hasPrefix("/fonts/") || req.path.hasPrefix("/brand/"):
            serveAsset(req.path, res)
        case req.path.hasPrefix("/p/"):
            await proxy(req, res)
        default:
            res.error(404, "not found")
        }
    }

    // — the page ————————————————————————————————————————————————

    /// Read fresh every time: the page is small, this is loopback, and a rebuilt page should appear on reload.
    private func serveIndex(_ res: HTTPResponse) {
        guard var html = try? String(contentsOf: webRoot.appendingPathComponent("index.html"), encoding: .utf8) else {
            res.text(500, "index.html could not be read from the app bundle")
            return
        }
        html = html
            .replacingOccurrences(of: "__VERSION__", with: "v\(Version.short)")
            .replacingOccurrences(of: "__BUILD__", with: "\(Version.build) (\(Version.commit)) · \(Version.builtAt)")
        res.data(200, Data(html.utf8), contentType: "text/html; charset=utf-8")
    }

    private func info() -> [String: Any] {
        let lan = Prefs.mediaHostOverride ?? Scanner.lanIP() ?? "127.0.0.1"
        return [
            "build": "\(Version.build) (\(Version.commit)) · \(Version.builtAt)",
            "lan_ip": lan,
            "bound_host": "127.0.0.1",
            "lan_reachable": mediaListenerUp,
            "media_base": mediaBase as Any,
            "media_files": MediaKit.availableFiles(),
            "default_timeout": 15.0,
            "speech": MediaKit.speechAvailable,
            "voice": Prefs.speechVoice,
            "voices": MediaKit.voices(),
            "cidr": Scanner.localCIDR() ?? "",
            "utc": TimeText.useUTC,
        ]
    }

    private func serveStatic(_ req: HTTPRequest, _ res: HTTPResponse) {
        let name = String(req.path.dropFirst("/static/".count))
        guard let url = MediaKit.fileURL(name) else {
            res.error(404, "not found")
            return
        }
        res.file(url, contentType: "audio/wav")
    }

    private static let assetTypes = [
        "css": "text/css; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "ttf": "font/ttf", "svg": "image/svg+xml", "png": "image/png",
    ]

    /// Static files of the panel. Only known folders and file types, only plain names: no hidden
    /// files, no `..`, nothing outside the bundled `web/` folder.
    private func serveAsset(_ path: String, _ res: HTTPResponse) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        let plain: (String) -> Bool = { part in
            !part.isEmpty && !part.hasPrefix(".")
                && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        }
        guard parts.count >= 2, parts.allSatisfy(plain),
              let type = Self.assetTypes[(parts.last! as NSString).pathExtension.lowercased()] else {
            res.error(404, "not found")
            return
        }
        let url = webRoot.appendingPathComponent(parts.joined(separator: "/"))
        guard FileManager.default.fileExists(atPath: url.path) else {
            res.error(404, "not found")
            return
        }
        res.file(url, contentType: type)
    }

    // — speech ————————————————————————————————————————————————

    private func handleSay(_ req: HTTPRequest, _ res: HTTPResponse) async {
        guard req.method == "POST" else { res.error(405, "use POST"); return }
        guard mediaListenerUp, let base = mediaBase else {
            res.error(409, "the test-sound listener is off, so the speaker has nowhere to fetch the clip from")
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            res.error(400, "JSON body expected")
            return
        }
        let text = (object["text"] as? String) ?? ""
        let voice = (object["voice"] as? String) ?? Prefs.speechVoice
        // The voice name reaches a subprocess argument, so it is checked against the installed list
        // rather than merely pattern-matched.
        let installed = await Blocking.run { MediaKit.voices() }
        guard installed.isEmpty || installed.contains(voice) else {
            res.error(400, "“\(voice)” is not an installed voice on this Mac")
            return
        }
        do {
            let file = try await Blocking.run { try MediaKit.say(text: text, voice: voice) }
            res.json(200, ["file": file, "url": "\(base)/\(file)", "text": text, "voice": voice])
        } catch MediaKit.SpeechError.unavailable {
            res.error(501, "speech synthesis is not available on this Mac")
        } catch MediaKit.SpeechError.empty {
            res.error(400, "the text is empty")
        } catch {
            res.error(500, error.localizedDescription)
            AppLog.shared.add("speech failed: \(error.localizedDescription)", .error)
        }
    }

    // — network scan ————————————————————————————————————————————

    private func handleScan(_ req: HTTPRequest, _ res: HTTPResponse, streaming: Bool) async {
        let cidr = req.query["cidr"].flatMap { $0.isEmpty ? nil : $0 }
        if streaming {
            res.head(200, contentType: "application/x-ndjson; charset=utf-8", contentLength: nil,
                     extraHeaders: ["X-Accel-Buffering": "no"])
            do {
                try await Scanner.scan(cidr: cidr) { event in
                    guard !res.isCancelled else { return }
                    if let line = try? JSONSerialization.data(withJSONObject: event.jsonObject) {
                        res.write(line + Data("\n".utf8))
                    }
                }
            } catch {
                if let line = try? JSONSerialization.data(withJSONObject: ["ev": "error", "error": error.localizedDescription]) {
                    res.write(line + Data("\n".utf8))
                }
            }
            res.finish()
            return
        }

        var found: [Found] = []
        var resolved = cidr ?? Scanner.localCIDR() ?? ""
        do {
            try await Scanner.scan(cidr: cidr) { event in
                if case let .done(c, list, _, _, _) = event { resolved = c; found = list }
            }
        } catch {
            res.error(400, error.localizedDescription)
            return
        }
        let list = found.map { ["ip": $0.ip, "name": $0.name, "jid": $0.jid, "serial": $0.serial,
                                "model": $0.model, "mac": $0.mac, "api": $0.api] }
        res.json(200, ["cidr": resolved, "found": list])
    }

    // — the speaker proxy ————————————————————————————————————————

    /// /p/<base>/api/v1/<path> → http://<base>/api/v1/<path>. The panel fires these constantly, so
    /// only failures are logged.
    private func proxy(_ req: HTTPRequest, _ res: HTTPResponse) async {
        let rest = String(req.path.dropFirst("/p/".count))
        guard let marker = rest.range(of: "/api/v1/") else {
            res.error(400, "expected /p/<address>/api/v1/<path>")
            return
        }
        let base = String(rest[rest.startIndex..<marker.lowerBound])
        var path = String(rest[marker.upperBound...])
        guard ["GET", "HEAD", "PUT", "POST", "DELETE"].contains(req.method) else {
            res.error(405, "method not allowed")
            return
        }
        guard SpeakerAPI.validate(base: base) else {
            res.error(400, "“\(base)” is not a speaker address")
            return
        }
        if !req.query.isEmpty {
            // .alphanumerics also escapes "-", "_", ".", "~" — the RFC 3986 unreserved characters — so
            // a query name like position_ms reached the speaker as position%5Fms; some Mozart routes
            // don't decode query names before matching them, so the write silently failed.
            let encoded = req.query.map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? value
                return "\(k)=\(v)"
            }.joined(separator: "&")
            path += "?" + encoded
        }

        let timeout = min(120, max(1, Double(req.headers["x-timeout"] ?? "") ?? 15))
        guard let url = SpeakerAPI.url(base: base, path: path) else {
            res.error(400, "bad request path")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = req.method
        if !req.body.isEmpty {
            request.httpBody = req.body
            request.setValue(req.headers["content-type"] ?? "application/json", forHTTPHeaderField: "content-type")
        }

        do {
            let (data, response) = try await SpeakerAPI.session.data(for: request)
            LocalNetwork.markWorking()
            answered(base)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 502
            // Whatever the device says, the answer is data, never a page: a device on the network
            // must not be able to run script with the panel's privileges.
            let upstream = http?.value(forHTTPHeaderField: "content-type")?.lowercased() ?? ""
            let type = upstream.contains("json") ? "application/json" : "text/plain; charset=utf-8"
            if status >= 500 {
                AppLog.shared.add("\(base) \(req.method) \(path) → \(status)", .warn)
            }
            res.data(status, data, contentType: type)
        } catch let error as URLError where error.code == .timedOut {
            failed(base, "\(req.method) \(path): no answer within \(Int(timeout)) s")
            res.json(504, ["error": "speaker did not answer within \(Int(timeout)) s"])
        } catch let error as URLError where error.code == .notConnectedToInternet {
            LocalNetwork.markBlocked()
            let message = LocalNetwork.isBlocked ? LocalNetwork.explanation : error.localizedDescription
            failed(base, "\(req.method) \(path): \(message)")
            res.json(502, ["error": message])
        } catch {
            failed(base, "\(req.method) \(path): \(error.localizedDescription)")
            res.json(502, ["error": error.localizedDescription])
        }
    }

    private func failed(_ base: String, _ text: String) {
        let first = lock.withLock { failing.insert(base).inserted }
        if first {
            AppLog.shared.add("\(base) \(text) — not logged again until this address answers", .error)
        }
    }

    private func answered(_ base: String) {
        let recovered = lock.withLock { failing.remove(base) != nil }
        if recovered { AppLog.shared.add("\(base) answers again", .good) }
    }
}
