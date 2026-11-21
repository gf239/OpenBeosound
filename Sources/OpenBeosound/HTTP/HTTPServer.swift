import AppKit
import Foundation
import Network

/// A small HTTP/1.1 server. Two of these run inside the app: one on loopback for the panel and its
/// API calls, one on the LAN serving only the test sounds the speakers download for themselves.
final class HTTPServer: @unchecked Sendable {
    enum Failure: LocalizedError {
        case couldNotBind(UInt16, String)
        var errorDescription: String? {
            if case let .couldNotBind(port, why) = self {
                return port == 0 ? "could not bind a port: \(why)" : "could not bind port \(port): \(why)"
            }
            return nil
        }
    }

    /// Lets two racing callers share one continuation without a double-resume crash: start()'s readiness
    /// handler and its 5 s timeout fallback both run on the concurrent `queue` and either may get there
    /// first. A captured local `var` guarded by a lock does the same job but the Swift 6 Sendable checker
    /// cannot see through the lock to know that; a small `@unchecked Sendable` box sidesteps that.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        /// True the first time this is called, false every time after.
        func first() -> Bool { lock.withLock { defer { fired = true }; return !fired } }
    }

    let handler: HTTPHandling?
    private let requestedPort: UInt16
    private let loopbackOnly: Bool
    private let queue = DispatchQueue(label: "openbeosound.http", attributes: .concurrent)
    private var listener: NWListener?
    private let lock = NSLock()
    private var live: [ObjectIdentifier: HTTPConnection] = [:]

    /// Open connections allowed at once. The panel needs a handful; anything past this is refused,
    /// so a client on the network cannot exhaust the app's file descriptors.
    static let maxConnections = 64
    /// Largest request body accepted. The LAN listener serves only GETs for test sounds, so it takes none.
    let maxBodyBytes: Int

    /// Called after every completed response, with the status that was sent.
    var onRequest: ((HTTPRequest, Int) -> Void)?
    /// Called if the listener fails after it started: a torn-down interface, a port reclaimed across
    /// sleep and wake.
    var onFailure: ((String) -> Void)?

    init(port: UInt16, loopbackOnly: Bool, handler: HTTPHandling) {
        self.requestedPort = port
        self.loopbackOnly = loopbackOnly
        self.handler = handler
        self.maxBodyBytes = loopbackOnly ? 8 * 1024 * 1024 : 0
    }

    /// Binds and starts listening; returns the port actually bound, which matters when 0 was asked for.
    /// Awaits the listener's readiness without blocking a thread. A port already in use fails at once;
    /// a network stack still coming up at login can take seconds, hence the 5 s limit.
    @discardableResult
    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        let port = NWEndpoint.Port(rawValue: requestedPort) ?? .any
        if loopbackOnly {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        }

        let created: NWListener
        do {
            created = loopbackOnly ? try NWListener(using: params) : try NWListener(using: params, on: port)
        } catch {
            throw Failure.couldNotBind(requestedPort, error.localizedDescription)
        }

        let once = ResumeOnce()
        let failure: String? = await withCheckedContinuation { continuation in
            @Sendable func resume(_ result: String?) {
                guard once.first() else { return }
                continuation.resume(returning: result)
            }
            created.stateUpdateHandler = { state in
                switch state {
                case .ready: resume(nil)
                case .failed(let error): resume(error.localizedDescription)
                case .cancelled: resume(nil)
                default: break
                }
            }
            created.newConnectionHandler = { [weak self] nw in
                guard let self else { nw.cancel(); return }
                let c = HTTPConnection(connection: nw, server: self, queue: self.queue)
                let admitted = self.lock.withLock { () -> Bool in
                    guard self.live.count < Self.maxConnections else { return false }
                    self.live[ObjectIdentifier(c)] = c
                    return true
                }
                guard admitted else { nw.cancel(); return }
                c.start()
            }
            created.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { resume("the listener did not become ready within 5 s") }
        }
        if let failure {
            created.cancel()
            throw Failure.couldNotBind(requestedPort, failure)
        }
        guard let bound = created.port?.rawValue else {
            created.cancel()
            throw Failure.couldNotBind(requestedPort, "the listener reported no port")
        }
        listener = created
        // Replace the one-shot readiness handler with a persistent one now that start() is done, so a
        // failure later in the listener's life is actually seen instead of silently doing nothing.
        created.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.onFailure?(error.localizedDescription) }
        }
        return bound
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let all = lock.withLock { () -> [HTTPConnection] in
            let v = Array(live.values); live.removeAll(); return v
        }
        all.forEach { $0.cancel() }
    }

    func remove(_ c: HTTPConnection) {
        lock.withLock { _ = live.removeValue(forKey: ObjectIdentifier(c)) }
    }
}
