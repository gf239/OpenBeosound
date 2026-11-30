import Foundation
import Testing
@testable import OpenBeosound

/// The session that SpeakerAPI and the proxy share follows no redirect: a device could otherwise send the
/// request on to any address, public ones included. Serialised: both tests read what the stub recorded.
@Suite(.serialized) struct SpeakerSessionTests {
    /// Stands in for the network and records every URL it is asked for. The speaker's address answers with
    /// a redirect to a public address; any other address answers 200.
    final class Stub: URLProtocol {
        static let lock = NSLock()
        nonisolated(unsafe) static var requested: [String] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let url = request.url!
            Self.lock.withLock { Self.requested.append(url.absoluteString) }
            if url.host == "192.168.1.20" {
                let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": "http://8.8.8.8/"])!
                let next = URLRequest(url: URL(string: "http://8.8.8.8/")!)
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
                client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            } else {
                let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test func followsNoRedirect() async throws {
        #expect(SpeakerAPI.session.delegate is SpeakerAPI.NoRedirects)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let session = URLSession(configuration: config, delegate: SpeakerAPI.NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        Stub.lock.withLock { Stub.requested = [] }
        let (_, response) = try await session.data(for: URLRequest(url: URL(string: "http://192.168.1.20/api/v1/state")!))
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(Stub.lock.withLock { Stub.requested } == ["http://192.168.1.20/api/v1/state"])
    }

    /// SpeakerAPI.fetch, which SpeakerAPI.send and the proxy read every answer with, follows none either, even
    /// in a session without that delegate.
    @Test func fetchFollowsNoRedirect() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        Stub.lock.withLock { Stub.requested = [] }
        let (_, response) = try await SpeakerAPI.fetch(URLRequest(url: URL(string: "http://192.168.1.20/api/v1/state")!),
                                                       timeout: 5, session: session)
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(Stub.lock.withLock { Stub.requested } == ["http://192.168.1.20/api/v1/state"])
    }
}
