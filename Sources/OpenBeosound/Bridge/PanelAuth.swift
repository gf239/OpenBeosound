import Foundation
import Security

/// Who may use the panel listener on 127.0.0.1.
///
/// The listener can control every speaker, so a page open in some browser tab must not be able to use
/// it. Three checks, all required:
/// - `Host` is 127.0.0.1 on the listener's port. A DNS-rebinding page arrives with its own host name.
///   The app opens the panel by that address only, so "localhost", which can also name `[::1]` where
///   another program may hold the same port, is refused.
/// - `Origin`, when the browser sends one, is the panel itself. Cross-site fetches and WebSockets carry
///   the attacker's origin.
/// - A session cookie set from a secret that only the app knows. The app opens the panel at
///   `/session?t=<secret>`; the answer sets an HttpOnly, SameSite=Strict cookie and redirects to `/`.
///   A cross-site request never carries a SameSite=Strict cookie.
final class PanelAuth: @unchecked Sendable {
    static let cookieName = "obs_session"

    let secret: String
    private let lock = NSLock()
    private var _port: UInt16 = 0

    /// Set once the listener is bound; until then nothing is authorised.
    var port: UInt16 {
        get { lock.withLock { _port } }
        set { lock.withLock { _port = newValue } }
    }

    init(secret: String = PanelAuth.randomSecret()) { self.secret = secret }

    static func randomSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "no system randomness")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The address the app opens to start a session.
    var sessionURL: URL? {
        let p = port
        return p == 0 ? nil : URL(string: "http://127.0.0.1:\(p)/session?t=\(secret)")
    }

    /// Host and Origin belong to this listener.
    func isLocal(_ req: HTTPRequest) -> Bool {
        let p = port
        guard p != 0, let host = req.headers["host"]?.lowercased(), host == "127.0.0.1:\(p)" else { return false }
        if let origin = req.headers["origin"]?.lowercased() {
            return origin == "http://127.0.0.1:\(p)"
        }
        return true
    }

    func hasSession(_ req: HTTPRequest) -> Bool {
        guard let cookie = req.headers["cookie"] else { return false }
        for part in cookie.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            if kv.hasPrefix(Self.cookieName + "="), Self.equal(String(kv.dropFirst(Self.cookieName.count + 1)), secret) {
                return true
            }
        }
        return false
    }

    func isAuthorized(_ req: HTTPRequest) -> Bool { isLocal(req) && hasSession(req) }

    /// `GET /session?t=<secret>`: start a session, then show the panel.
    func startSession(_ req: HTTPRequest, _ res: HTTPResponse) {
        guard isLocal(req), let t = req.query["t"], Self.equal(t, secret) else {
            res.text(403, "This link is not valid. Open the full panel from OpenBeosound in the menu bar.")
            return
        }
        res.data(303, Data(), contentType: "text/plain; charset=utf-8", extraHeaders: [
            "Location": "/",
            "Set-Cookie": "\(Self.cookieName)=\(secret); Path=/; HttpOnly; SameSite=Strict",
        ])
    }

    /// Compares in time independent of where the strings differ.
    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
