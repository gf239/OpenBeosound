import Darwin
import Foundation

/// A device found on the subnet. `api` is "ok" for a speaker that answered the Mozart API, or
/// "silent" for a Bang & Olufsen MAC whose REST backend is not responding — which is exactly how a
/// speaker with a hung API looks, and worth showing rather than hiding.
struct Found {
    let ip: String, name: String, jid: String, serial: String, model: String, mac: String, api: String
}

enum ScanEvent {
    case start(cidr: String, hosts: Int)
    case open(ip: String, done: Int)
    case progress(done: Int, open: Int, closed: [String], secs: Double)
    case identify(hosts: [String], secs: Double)
    case found(Found, secs: Double)
    case other(ip: String, why: String, mac: String, secs: Double)
    case done(cidr: String, found: [Found], hosts: Int, open: Int, secs: Double)

    /// The exact shapes the panel's NDJSON reader expects; they must not drift.
    var jsonObject: [String: Any] {
        switch self {
        case let .start(cidr, hosts):
            return ["ev": "start", "cidr": cidr, "hosts": hosts, "parallel": Scanner.batchSize, "port_timeout": Scanner.portTimeout]
        case let .open(ip, done):
            return ["ev": "open", "ip": ip, "done": done]
        case let .progress(done, open, closed, secs):
            return ["ev": "progress", "done": done, "open": open, "closed": closed, "secs": secs]
        case let .identify(hosts, secs):
            return ["ev": "identify", "hosts": hosts, "secs": secs]
        case let .found(f, secs):
            return ["ev": "found", "ip": f.ip, "name": f.name, "jid": f.jid, "serial": f.serial,
                    "model": f.model, "mac": f.mac, "api": f.api, "secs": secs]
        case let .other(ip, why, mac, secs):
            return ["ev": "other", "ip": ip, "why": why, "mac": mac, "secs": secs]
        case let .done(cidr, found, hosts, open, secs):
            let list = found.map { ["ip": $0.ip, "name": $0.name, "jid": $0.jid, "serial": $0.serial,
                                    "model": $0.model, "mac": $0.mac, "api": $0.api] }
            return ["ev": "done", "cidr": cidr, "found": list, "hosts": hosts, "open": open, "secs": secs]
        }
    }
}

/// Sweeps the local subnet for Mozart speakers: TCP connect on port 80 everywhere, then ask whoever
/// answered who they are. A /23 finishes in a few seconds.
enum Scanner {
    static let batchSize = 128
    static let portTimeout = 0.8
    static let apiTimeout = 2.5
    static let identifyParallel = 16

    enum Failure: LocalizedError {
        case badCIDR(String), tooLarge(String), notPrivate(String), noNetwork
        var errorDescription: String? {
            switch self {
            case .badCIDR(let s):  return "“\(s)” is not a subnet in CIDR form, for example 192.168.1.0/24"
            case .notPrivate(let s): return "\(s) is not a private or link-local network; a sweep only covers 10.x, 172.16–31.x, 192.168.x and 169.254.x"
            case .tooLarge(let s): return "\(s) is too large to sweep (up to /20)"
            case .noNetwork:       return "this Mac has no Wi-Fi or Ethernet address to scan from"
            }
        }
    }

    // — the Mac's own network ————————————————————————————————————————

    /// The address and netmask of the first real interface: Wi-Fi or Ethernet, never a VPN tunnel,
    /// never AWDL, never loopback — a scan of a tunnel's subnet finds nothing and wastes seconds.
    private static func primaryInterface() -> (ip: String, mask: String)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var candidates: [(name: String, ip: String, mask: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            // IFF_RUNNING, not just IFF_UP: a wired en0 with no cable plugged in is administratively up
            // but has no link, and would otherwise be preferred over a perfectly good Wi-Fi interface.
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.pointee.ifa_netmask else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard !name.hasPrefix("utun"), !name.hasPrefix("awdl"), !name.hasPrefix("llw"),
                  !name.hasPrefix("bridge"), !name.hasPrefix("ipsec") else { continue }

            func text(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var copy = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                inet_ntop(AF_INET, &copy, &buffer, socklen_t(INET_ADDRSTRLEN))
                return String(cString: buffer)
            }
            let ip = text(addr)
            // A self-assigned link-local address means DHCP failed on this interface — never the one to scan from.
            guard !ip.hasPrefix("169.254.") else { continue }
            candidates.append((name, ip, text(netmask)))
        }
        // The interface the default route uses is the network the user is on (Ethernet on a dock beats
        // a second Wi-Fi); without a default route, prefer the built-in en0, then any other en*.
        let routed = defaultRouteSourceIP()
        let preferred = candidates.first { $0.ip == routed }
            ?? candidates.first { $0.name == "en0" }
            ?? candidates.first { $0.name.hasPrefix("en") }
            ?? candidates.first
        guard let chosen = preferred else { return nil }
        return (chosen.ip, chosen.mask)
    }

    /// The local address the system would send from to reach the internet. Connecting a UDP socket only
    /// selects a route; no packet is sent.
    private static func defaultRouteSourceIP() -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var remote = sockaddr_in()
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = in_port_t(53).bigEndian
        inet_pton(AF_INET, "1.1.1.1", &remote.sin_addr)
        let connected = withUnsafePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &local.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }

    static func lanIP() -> String? { primaryInterface()?.ip }

    /// nil when the Mac has no usable interface: a sweep of an invented subnet would only find nothing slowly.
    /// Clamped to /20 (the widest `scan(cidr:)` accepts): the interface's own prefix can be much wider
    /// (a corporate /16), and without this the auto-detect path (an empty CIDR field) would throw
    /// "too large to sweep" on every attempt.
    static func localCIDR() -> String? {
        guard let iface = primaryInterface(),
              let ip = ipv4(iface.ip), let mask = ipv4(iface.mask) else { return nil }
        let bits = (0..<32).reduce(0) { $0 + Int((mask >> UInt32(31 - $1)) & 1) }
        let clampedBits = max(bits, 20)
        let clampedMask = ~UInt32(0) << UInt32(32 - clampedBits)
        let network = ip & clampedMask
        return "\(text(network))/\(clampedBits)"
    }

    /// The MAC from the ARP cache, which is how a speaker with a dead REST API is still identified
    /// as Bang & Olufsen hardware (OUI 00:09:A7). Off the cooperative pool: up to `identifyParallel`
    /// (16) of these can run at once, each blocking on Process + waitUntilExit(), which would otherwise
    /// starve the pool's small thread count of everything else the app needs it for.
    static func arpMAC(_ ip: String) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
                p.arguments = ["-n", ip]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { continuation.resume(returning: ""); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                guard let out = String(data: data, encoding: .utf8),
                      let at = out.range(of: " at ") else { continuation.resume(returning: ""); return }
                let rest = out[at.upperBound...]
                let mac = rest.prefix { $0.isHexDigit || $0 == ":" }
                continuation.resume(returning: mac.contains(":") ? String(mac) : "")
            }
        }
    }

    private static func ipv4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for p in parts {
            guard let byte = UInt8(p) else { return nil }
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    private static func text(_ v: UInt32) -> String {
        "\((v >> 24) & 255).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)"
    }

    // — the sweep ————————————————————————————————————————————————

    static func scan(cidr requested: String?, onEvent: @escaping (ScanEvent) -> Void) async throws {
        let trimmed = requested?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cidr = (trimmed?.isEmpty == false ? trimmed : localCIDR()) else { throw Failure.noNetwork }
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let base = ipv4(String(parts[0])), let bits = Int(parts[1]), (0...32).contains(bits) else {
            throw Failure.badCIDR(cidr)
        }
        let size = bits >= 32 ? 1 : (UInt64(1) << UInt64(32 - bits))
        guard size <= 4096 else { throw Failure.tooLarge(cidr) }

        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits)
        let network = base & mask
        // The sweep opens a connection to every address, so it stays inside the ranges a speaker can
        // be in, the same ones SpeakerAPI.validate accepts.
        guard SpeakerAPI.isSpeakerAddress(text(network)),
              SpeakerAPI.isSpeakerAddress(text(network &+ UInt32(size - 1))) else { throw Failure.notPrivate(cidr) }
        // Skip the network and broadcast addresses: nothing answers there and probing them is noise.
        // A /31 (size 2) is the RFC 3021 exception — it has no network/broadcast address, both are hosts.
        let hosts: [String] = size == 1 ? [text(network)]
            : size == 2 ? [text(network), text(network &+ 1)]
            : (1..<(size - 1)).map { text(network &+ UInt32($0)) }
        try await scan(hosts, of: cidr, onEvent: onEvent)
    }

    /// What `scan(cidr:)` does once it has checked the subnet: `port` on each of `hosts`, then who answered.
    /// Tests pass loopback addresses and a port here. Stopped while a batch runs or waits for its turn, it
    /// reports every address it tried and throws CancellationError.
    static func scan(_ hosts: [String], of cidr: String, port: UInt16 = 80,
                     onEvent: @escaping (ScanEvent) -> Void) async throws {
        // Uptimes, as for a batch's deadline: setting the clock back must not stop the progress or make it negative.
        let started = DispatchTime.now().uptimeNanoseconds
        func seconds() -> Double { (Double(DispatchTime.now().uptimeNanoseconds - started) / 100_000_000).rounded() / 10 }

        onEvent(.start(cidr: cidr, hosts: hosts.count))

        var open: [String] = []
        var closedSinceProgress: [String] = []
        var done = 0
        var lastProgress = started
        func reportProgress() {
            onEvent(.progress(done: done, open: open.count, closed: closedSinceProgress, secs: seconds()))
            closedSinceProgress.removeAll()
            lastProgress = DispatchTime.now().uptimeNanoseconds
        }

        for chunk in stride(from: 0, to: hosts.count, by: batchSize).map({ Array(hosts[$0..<min($0 + batchSize, hosts.count)]) }) {
            try Task.checkCancellation()
            await connectSweep(chunk, port: port, timeout: portTimeout) { ip, answered in
                done += 1
                if answered {
                    open.append(ip)
                    onEvent(.open(ip: ip, done: done))
                } else {
                    closedSinceProgress.append(ip)
                }
                // The panel draws a cell per address as it resolves, so progress is reported on a
                // time cadence rather than once a batch finishes.
                if DispatchTime.now().uptimeNanoseconds - lastProgress >= 150_000_000 { reportProgress() }
            }
            // Stopped during this batch or while it waited: the sweep ends as stopped, and "Stopped after"
            // counts what it tried.
            if Task.isCancelled {
                if !closedSinceProgress.isEmpty { reportProgress() }
                throw CancellationError()
            }
        }
        if !closedSinceProgress.isEmpty { reportProgress() }

        open.sort { (ipv4($0) ?? 0) < (ipv4($1) ?? 0) }
        onEvent(.identify(hosts: open, secs: seconds()))

        // Whoever answered on port 80 is asked who it is, sixteen at a time: an office subnet has
        // printers and routers on port 80 too, and each silent one costs an API timeout.
        var found: [Found] = []
        try await withThrowingTaskGroup(of: (String, Identity).self) { group in
            var queue = open.makeIterator()
            var inFlight = 0
            while inFlight < identifyParallel, let ip = queue.next() {
                group.addTask { (ip, await identify(ip)) }
                inFlight += 1
            }
            while let (ip, identity) = try await group.next() {
                inFlight -= 1
                try Task.checkCancellation()
                switch identity {
                case .speaker(let f):
                    found.append(f)
                    onEvent(.found(f, secs: seconds()))
                case .notSpeaker(let why, let mac):
                    if mac.lowercased().hasPrefix("00:09:a7") || mac.lowercased().hasPrefix("0:9:a7") {
                        let f = Found(ip: ip, name: "", jid: "", serial: "", model: "Bang & Olufsen device", mac: mac, api: "silent")
                        found.append(f)
                        onEvent(.found(f, secs: seconds()))
                    } else {
                        onEvent(.other(ip: ip, why: why, mac: mac, secs: seconds()))
                    }
                }
                if let next = queue.next() {
                    group.addTask { (next, await identify(next)) }
                    inFlight += 1
                }
            }
        }
        found.sort { (ipv4($0.ip) ?? 0) < (ipv4($1.ip) ?? 0) }
        onEvent(.done(cidr: cidr, found: found, hosts: hosts.count, open: open.count, secs: seconds()))
    }

    private enum Identity {
        case speaker(Found)
        case notSpeaker(why: String, mac: String)
    }

    private static func identify(_ ip: String) async -> Identity {
        // Checked up front so a host whose turn comes up after Stop was pressed does not still spend
        // two full apiTimeout round trips (plus an arp lookup) before the sweep actually ends.
        if Task.isCancelled { return .notSpeaker(why: "cancelled", mac: "") }
        guard let me = try? await SpeakerAPI.json(base: ip, path: "beolink/self", timeout: apiTimeout) as? [String: Any] else {
            return .notSpeaker(why: "port 80 open, no answer from the Mozart API", mac: await arpMAC(ip))
        }
        guard let jid = me["jid"] as? String, jid.contains("@products.bang-olufsen.com") else {
            return .notSpeaker(why: "web server, no Mozart API", mac: await arpMAC(ip))
        }
        let idParts = jid.split(separator: "@").first?.split(separator: ".").map(String.init) ?? []
        var model = idParts.first == "3150" ? "Beolab 8" : (idParts.first.map { "type \($0)" } ?? "?")
        let info = try? await SpeakerAPI.json(base: ip, path: "product/info", timeout: apiTimeout) as? [String: Any]
        let production = info?["production"] as? [String: Any]
        if let production { model = production["productDefaultName"] as? String ?? model }
        return .speaker(Found(ip: ip, name: me["friendlyName"] as? String ?? "", jid: jid,
                              serial: serialNumber(jid: jid, production: production), model: model,
                              mac: await arpMAC(ip), api: "ok"))
    }

    /// The serial number as a sweep records it: the one in product/info, otherwise the third part of the
    /// jid ("<type>.<…>.<serial>@products.bang-olufsen.com").
    static func serialNumber(jid: String, production: [String: Any]?) -> String {
        let idParts = jid.split(separator: "@").first?.split(separator: ".").map(String.init) ?? []
        return production?["serialNumber"] as? String ?? (idParts.count > 2 ? idParts[2] : "")
    }

    /// Asks one speaker for its serial number with the requests of a sweep, so that a speaker added by
    /// its address can be recognised at a new one. nil when it does not answer as a Mozart speaker.
    static func serialNumber(of ip: String) async -> String? {
        guard let me = try? await SpeakerAPI.json(base: ip, path: "beolink/self", timeout: apiTimeout) as? [String: Any],
              let jid = me["jid"] as? String, jid.contains("@products.bang-olufsen.com") else { return nil }
        let info = try? await SpeakerAPI.json(base: ip, path: "product/info", timeout: apiTimeout) as? [String: Any]
        let serial = serialNumber(jid: jid, production: info?["production"] as? [String: Any])
        return serial.isEmpty ? nil : serial
    }

    /// Runs the connect batches of every sweep, one batch at a time. ScanModel's sweep and the full panel's
    /// can run at once, and two batches of sockets can pass the 256 open files a process is first allowed:
    /// an address whose socket could not be opened would be reported closed.
    private static let connectQueue = DispatchQueue(label: "openbeosound.sweep", qos: .userInitiated)

    /// Set from a sweep's task when it is stopped, read on `connectQueue`.
    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isSet: Bool { lock.withLock { stopped } }
        func set() { lock.withLock { stopped = true } }
    }

    /// Non-blocking connects for one batch, resolved together with poll(). Each host is reported from
    /// `connectQueue` the moment its result is known, so the panel's grid fills in as the sweep runs rather
    /// than jumping a batch at a time. The caller is suspended throughout, so its counters are only
    /// ever touched from here. Every descriptor is closed on every path: a 510-host sweep must not leak.
    /// A batch whose sweep is stopped while it waits for its turn connects to nothing and reports nothing.
    /// Tests pass a port on loopback.
    static func connectSweep(_ hosts: [String], port: UInt16 = 80, timeout: Double,
                             onResult: @escaping (String, Bool) -> Void) async {
        let stop = StopFlag()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                connectQueue.async {
                    // Stopped while another sweep's batch ran: no connect may go out after Stop.
                    guard !stop.isSet else { continuation.resume(); return }
                    var sockets: [(fd: Int32, ip: String)] = []

                    for ip in hosts {
                        let fd = socket(AF_INET, SOCK_STREAM, 0)
                        guard fd >= 0 else { onResult(ip, false); continue }
                        var flags = fcntl(fd, F_GETFL, 0)
                        flags |= O_NONBLOCK
                        _ = fcntl(fd, F_SETFL, flags)

                        var addr = sockaddr_in()
                        addr.sin_family = sa_family_t(AF_INET)
                        addr.sin_port = port.bigEndian
                        addr.sin_addr.s_addr = inet_addr(ip)
                        let outcome = withUnsafePointer(to: &addr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                        if outcome == 0 {
                            onResult(ip, true)
                            close(fd)
                        } else if errno == EINPROGRESS {
                            sockets.append((fd, ip))
                        } else {
                            onResult(ip, false)          // refused or unreachable: an answer, just not a useful one
                            close(fd)
                        }
                    }

                    var fds = sockets.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                    let deadline = (DispatchTime.now() + timeout).uptimeNanoseconds
                    var pending = fds.count
                    while pending > 0, let remaining = pollTimeout(until: deadline, now: DispatchTime.now().uptimeNanoseconds) {
                        let ready = poll(&fds, nfds_t(fds.count), remaining)
                        if ready < 0 {
                            // An interrupted syscall (for example SIGCHLD from a concurrent arp process) is not a
                            // timeout: retrying preserves every fd's remaining window instead of reporting
                            // all of them closed just because a signal happened to land during this wait.
                            if errno == EINTR { continue }
                            break
                        }
                        if ready == 0 { break }
                        for index in fds.indices where fds[index].fd >= 0 && fds[index].revents != 0 {
                            var error: Int32 = 0
                            var length = socklen_t(MemoryLayout<Int32>.size)
                            let rc = getsockopt(fds[index].fd, SOL_SOCKET, SO_ERROR, &error, &length)
                            let reachable = rc == 0 && error == 0 && fds[index].revents & Int16(POLLOUT) != 0
                            onResult(sockets[index].ip, reachable)
                            close(fds[index].fd)
                            fds[index].fd = -1                                  // poll ignores a negative descriptor
                            pending -= 1
                        }
                    }
                    for index in fds.indices where fds[index].fd >= 0 {
                        onResult(sockets[index].ip, false)                      // still connecting when time ran out
                        close(fds[index].fd)
                    }
                    continuation.resume()
                }
            }
        } onCancel: {
            stop.set()
        }
    }

    /// How long a batch's poll() may wait, in milliseconds, at least 1; nil once `deadline` has passed. Both are
    /// uptimes in nanoseconds, not the wall clock: setting the clock back must not lengthen a batch, which every
    /// sweep waits for. The result never overflows poll's Int32.
    static func pollTimeout(until deadline: UInt64, now: UInt64) -> Int32? {
        guard now < deadline else { return nil }
        return Int32(clamping: max(1, (deadline - now) / 1_000_000))
    }
}
