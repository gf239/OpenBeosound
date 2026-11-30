import Foundation

/// The upstream half of one /ws/<ip> connection. HTTPConnection owns the browser channel and hands it over
/// once the handshake is done; `detach` is how it says the browser went away.
protocol WebSocketPeer: AnyObject {
    func attach(_ channel: WebSocketChannel)
    func detach()
}

/// Bridges one browser channel to a speaker's notification socket (ws://<ip>:9339/).
///
/// Single use: one browser connection, one SpeakerSocket. The page reconnects five seconds after a close,
/// which produces a fresh channel and a fresh instance rather than a revived one.
///
/// The whole of the browser side is reached through three members of WebSocketChannel, and nothing else:
///     var onText: ((String) -> Void)?             // text the browser sent, already reassembled
///     func send(_ frame: WSFrame)
///     func close(code: UInt16, reason: String)
/// Ping, pong and the closing handshake stay with the channel; this type only ever carries text.
final class SpeakerSocket: WebSocketPeer {
    private static let notificationPort = 9339
    private static let pingInterval: TimeInterval = 20

    /// Its own session: a notification socket sits idle for minutes at a time and must not inherit the
    /// short request timeout SpeakerAPI uses for one-shot calls. The 20 s ping keeps it well inside this one.
    /// Like that session, it follows no redirect: the handshake must end at the speaker it was sent to.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: SpeakerAPI.NoRedirects(), delegateQueue: nil)
    }()

    private let ip: String
    private let lock = NSLock()
    private let queue: DispatchQueue

    private var channel: WebSocketChannel?
    private var task: URLSessionWebSocketTask?
    private var pinger: DispatchSourceTimer?
    private var stopped = false

    init(ip: String) {
        self.ip = ip
        self.queue = DispatchQueue(label: "openbeosound.speakersocket.\(ip)")
    }

    func attach(_ channel: WebSocketChannel) {
        guard let url = URL(string: "ws://\(ip):\(Self.notificationPort)/") else {
            report("bad speaker address \(ip)", to: channel)
            return
        }

        let upstream = Self.session.webSocketTask(with: url)
        upstream.maximumMessageSize = WSFraming.maxPayloadBytes

        lock.lock()
        guard !stopped else {
            lock.unlock()
            upstream.cancel()
            report("the browser connection already closed", to: channel)
            return
        }
        guard self.channel == nil else {
            lock.unlock()
            upstream.cancel()
            report("this bridge is already in use", to: channel)
            return
        }
        self.channel = channel
        self.task = upstream
        lock.unlock()

        // The channel deals with ping/pong and close itself; the bridge only ever carries text.
        channel.onText = { [weak self] text in self?.sendUpstream(text) }

        // detach() can land between adopting the channel and installing that handler; leaving a live
        // handler on a channel this bridge has already dropped would keep the closure alive for nothing.
        if lock.withLock({ stopped }) {
            channel.onText = nil
            upstream.cancel(with: .goingAway, reason: nil)
            return
        }

        upstream.resume()
        receiveNext(upstream)
        startPinging(upstream)
    }

    func detach() {
        guard let (channel, task, timer) = teardown() else { return }
        channel?.onText = nil
        timer?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
    }

    // — pumps ————————————————————————————————————————————————

    private func sendUpstream(_ text: String) {
        guard let task = lock.withLock({ self.task }) else { return }
        task.send(.string(text)) { [weak self] error in
            guard let error else { return }
            self?.fail(Self.describe(error))
        }
    }

    private func receiveNext(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.isCurrent(task) else { return }
            switch result {
            case .failure(let error):
                self.fail(Self.describe(error))
            case .success(let message):
                switch message {
                case .string(let text):
                    self.sendToBrowser(text)
                case .data(let data):
                    // The Mozart socket only ever sends text; forward a binary frame if it happens to decode.
                    if let text = String(data: data, encoding: .utf8) {
                        self.sendToBrowser(text)
                    } else {
                        AppLog.shared.add("\(self.ip): dropped a \(data.count)-byte binary WebSocket frame from the speaker", .warn)
                    }
                @unknown default:
                    break
                }
                self.receiveNext(task)
            }
        }
    }

    private func sendToBrowser(_ text: String) {
        guard let channel = lock.withLock({ self.channel }) else { return }
        channel.send(.text(text))
    }

    private func startPinging(_ task: URLSessionWebSocketTask) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, self.isCurrent(task) else { return }
            task.sendPing { [weak self] error in
                guard let error else { return }
                self?.fail("ping failed — \(Self.describe(error))")
            }
        }
        lock.lock()
        // A detach()/fail() that lands between attach()'s stopped re-check and this swap must not be
        // outrun: without this guard the timer could be installed after teardown() already ran, and
        // nobody would ever cancel it (it would keep firing a no-op ping every 20 s for good).
        guard !stopped, self.task === task else {
            lock.unlock()
            timer.cancel()
            return
        }
        let previous = pinger
        pinger = timer
        lock.unlock()
        previous?.cancel()
        timer.resume()
    }

    // — state ————————————————————————————————————————————————

    private func isCurrent(_ task: URLSessionWebSocketTask) -> Bool {
        lock.withLock { self.task === task }
    }

    /// Claims the shutdown exactly once and hands back what has to be torn down outside the lock.
    /// Returns nil when someone else already shut this bridge down.
    private func teardown() -> (WebSocketChannel?, URLSessionWebSocketTask?, DispatchSourceTimer?)? {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return nil }
        stopped = true
        let taken = (channel, task, pinger)
        channel = nil   // never retain the channel past the shutdown
        task = nil
        pinger = nil
        return taken
    }

    /// The upstream died. Tell the page in the shape it already understands, then close so it reconnects.
    private func fail(_ reason: String) {
        guard let (channel, task, timer) = teardown() else { return }
        timer?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        guard let channel else { return }
        channel.onText = nil
        channel.send(.text(Self.proxyError(reason)))
        channel.close(code: 1011, reason: "speaker socket lost")
    }

    /// The failure path for a channel that was never adopted, so there is nothing to tear down.
    private func report(_ reason: String, to channel: WebSocketChannel) {
        channel.send(.text(Self.proxyError(reason)))
        channel.close(code: 1011, reason: reason)
    }

    private static func proxyError(_ reason: String) -> String {
        let event: [String: Any] = ["eventType": "ProxyError", "eventData": ["error": reason]]
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"eventType":"ProxyError","eventData":{"error":"speaker socket failed"}}"#
        }
        return text
    }

    private static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "URLError \(urlError.errorCode): \(urlError.localizedDescription)"
        }
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
    }
}
