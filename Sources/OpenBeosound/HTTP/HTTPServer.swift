import Foundation
import Network

/// A small HTTP/1.1 server. Two of these run inside the app: one on loopback for the panel and its
/// API calls, one on the LAN serving only the test sounds and speech clips the speakers download for themselves.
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

    let handler: HTTPHandling
    private let requestedPort: UInt16
    private let loopbackOnly: Bool
    private let queue = DispatchQueue(label: "openbeosound.http", attributes: .concurrent)
    private var listener: NWListener?
    private let lock = NSLock()
    private var live: [ObjectIdentifier: HTTPConnection] = [:]

    /// Open connections allowed at once. The panel needs a handful; anything past this is refused,
    /// so a client on the network cannot exhaust the app's file descriptors.
    static let maxConnections = 64
    /// Open connections one address may hold at once on the listener the network reaches, so that one
    /// device cannot take every slot and stop the speakers' downloads. The panel listener has no such
    /// limit: all of its clients are this Mac.
    static let maxConnectionsPerClient = 8
    /// Largest request body accepted. The LAN listener serves only GET and HEAD for sound files, so it takes none.
    let maxBodyBytes: Int
    /// `maxConnectionsPerClient` on the LAN listener, nil on the panel listener.
    let connectionsPerClient: Int?
    /// How long a client gets to send each complete request (see HTTPConnection).
    let requestDeadline: TimeInterval

    /// Called after every completed response, with the status that was sent.
    var onRequest: ((HTTPRequest, Int) -> Void)?
    /// Called if the listener fails after it started: a torn-down interface, a port reclaimed across
    /// sleep and wake.
    var onFailure: ((String) -> Void)?

    /// `connectionsPerClient` nil gives the listener's own limit (`maxConnectionsPerClient` on the LAN
    /// listener, none on the panel listener). Tests set it, and a shorter `requestDeadline`.
    init(port: UInt16, loopbackOnly: Bool, handler: HTTPHandling,
         connectionsPerClient: Int? = nil, requestDeadline: TimeInterval = 20) {
        self.requestedPort = port
        self.loopbackOnly = loopbackOnly
        self.handler = handler
        self.maxBodyBytes = loopbackOnly ? 8 * 1024 * 1024 : 0
        self.connectionsPerClient = connectionsPerClient ?? (loopbackOnly ? nil : Self.maxConnectionsPerClient)
        self.requestDeadline = requestDeadline
    }

    /// TCP without delay, and on the panel listener bound to 127.0.0.1: the only thing that keeps the
    /// listener that controls every speaker off the network.
    static func parameters(port: UInt16, loopbackOnly: Bool) -> NWParameters {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        if loopbackOnly {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        }
        return params
    }

    /// Binds and starts listening; returns the port actually bound, which matters when 0 was asked for.
    /// Awaits the listener's readiness without blocking a thread. A port already in use fails at once;
    /// a network stack still coming up at login can take seconds, hence the 5 s limit.
    @discardableResult
    func start() async throws -> UInt16 {
        let params = Self.parameters(port: requestedPort, loopbackOnly: loopbackOnly)
        let port = NWEndpoint.Port(rawValue: requestedPort) ?? .any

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
                let (admitted, evicted) = self.admit(c)
                evicted?.cancel()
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
        // start() is done: from here on the handler reports a failure later in the listener's life.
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

    /// Connections open now. Tests wait on it.
    var openConnections: Int { lock.withLock { live.count } }

    /// Whether a new connection may stay, and which connection to close for it. A client at its own
    /// limit gets room by losing the connection it has left idle longest, as a client that keeps
    /// connections alive after each download would otherwise lock itself out. Only a connection that
    /// has answered a request and waits for the next is idle (see HTTPConnection.idleSince); with none
    /// idle, the new one is refused. The listener's own limit refuses only a connection that adds to the
    /// total, so a full listener still lets a client replace its idle connection.
    private func admit(_ c: HTTPConnection) -> (Bool, HTTPConnection?) {
        lock.withLock {
            var evicted: HTTPConnection?
            if let cap = connectionsPerClient {
                let same = live.values.filter { $0.remote == c.remote }
                if same.count >= cap {
                    let idle = same.compactMap { one in one.idleSince.map { (connection: one, since: $0) } }
                    guard let longest = idle.min(by: { $0.since < $1.since })?.connection else { return (false, nil) }
                    evicted = longest
                }
            }
            guard evicted != nil || live.count < Self.maxConnections else { return (false, nil) }
            if let evicted { live.removeValue(forKey: ObjectIdentifier(evicted)) }
            live[ObjectIdentifier(c)] = c
            return (true, evicted)
        }
    }
}
