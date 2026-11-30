import Foundation
import Testing
@testable import OpenBeosound

@Suite struct PanelAuthTests {
    private func request(path: String = "/info", query: [String: String] = [:], headers: [String: String]) -> HTTPRequest {
        HTTPRequest(method: "GET", path: path, query: query, headers: headers, body: Data(), remote: "127.0.0.1")
    }

    private func auth() -> PanelAuth {
        let a = PanelAuth(secret: "s3cret")
        a.port = 51234
        return a
    }

    @Test func acceptsThePanelItself() {
        let a = auth()
        #expect(a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "cookie": "obs_session=s3cret"])))
        #expect(a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "origin": "http://127.0.0.1:51234",
                                                 "cookie": "other=1; obs_session=s3cret"])))
    }

    @Test func refusesWithoutTheSessionCookie() {
        let a = auth()
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51234"])))
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "cookie": "obs_session=guess"])))
    }

    @Test func refusesDNSRebinding() {
        // The cookie would never be sent cross-site, but even with it a foreign Host is refused.
        let a = auth()
        #expect(!a.isAuthorized(request(headers: ["host": "evil.example:51234", "cookie": "obs_session=s3cret"])))
        // The app opens the panel at 127.0.0.1 only. "localhost" can also name [::1], where another program can hold the same port.
        #expect(!a.isAuthorized(request(headers: ["host": "localhost:51234", "cookie": "obs_session=s3cret"])))
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "origin": "http://localhost:51234",
                                                  "cookie": "obs_session=s3cret"])))
        #expect(!a.isAuthorized(request(headers: ["host": "[::1]:51234", "cookie": "obs_session=s3cret"])))
    }

    @Test func refusesCrossOriginRequests() {
        let a = auth()
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "origin": "https://evil.example",
                                                  "cookie": "obs_session=s3cret"])))
    }

    @Test func refusesOtherPortsOnThisMac() {
        // Another web server on this Mac is local too. Only the listener's own port is the panel.
        let a = auth()
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51235", "cookie": "obs_session=s3cret"])))
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:51234", "origin": "http://127.0.0.1:3000",
                                                  "cookie": "obs_session=s3cret"])))
    }

    @Test func refusesEverythingBeforeTheListenerIsBound() {
        let a = PanelAuth(secret: "s3cret")
        #expect(a.sessionURL == nil)
        #expect(!a.isAuthorized(request(headers: ["host": "127.0.0.1:0", "cookie": "obs_session=s3cret"])))
    }

    @Test func sessionURLCarriesTheSecret() {
        #expect(auth().sessionURL?.absoluteString == "http://127.0.0.1:51234/session?t=s3cret")
    }

    @Test func secretsAreRandomAndLong() {
        let a = PanelAuth.randomSecret(), b = PanelAuth.randomSecret()
        #expect(a.count == 64 && b.count == 64 && a != b)
    }

    @Test func equalComparesWholeStrings() {
        #expect(PanelAuth.equal("abc", "abc"))
        #expect(!PanelAuth.equal("abc", "abd"))
        #expect(!PanelAuth.equal("abc", "abcd"))
    }
}
