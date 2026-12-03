import Darwin
import Foundation
import Testing
@testable import OpenBeosound

/// The network scan's sweeps: the addresses a sweep probes, then its connect batches, on loopback only. One test at a
/// time: every batch in the process takes its turn on one queue.
@Suite(.serialized) struct SweepTests {
    /// Why `Scanner.sweepHosts` refused `cidr`, in short, or nil when it did not. A pattern names the module, as
    /// Foundation has a Scanner too.
    private static func refusal(_ cidr: String) -> String? {
        do { _ = try Scanner.sweepHosts(cidr); return nil }
        catch OpenBeosound.Scanner.Failure.badCIDR { return "not a subnet" }
        catch OpenBeosound.Scanner.Failure.tooLarge { return "too large" }
        catch OpenBeosound.Scanner.Failure.notPrivate { return "not private" }
        catch { return "\(error)" }
    }

    /// A subnet is probed without its network and broadcast addresses, where nothing answers. An address typed with a
    /// prefix length stands for its subnet, and the sweep reports the subnet: the full panel draws its grid from that.
    @Test(arguments: ["192.168.1.0/24", "192.168.1.20/24"])
    func sweepsASubnetWithoutItsNetworkAndBroadcastAddresses(_ cidr: String) throws {
        let swept = try Scanner.sweepHosts(cidr)
        #expect(swept.subnet == "192.168.1.0/24")
        #expect(swept.hosts == (1...254).map { "192.168.1.\($0)" })
    }

    /// A /31 has no network or broadcast address (RFC 3021), and a /32 is one address: each is probed whole.
    @Test func sweepsEveryAddressOfASlash31OrASlash32() throws {
        let two = try Scanner.sweepHosts("10.0.0.5/31"), one = try Scanner.sweepHosts("10.0.0.5/32")
        #expect(two.subnet == "10.0.0.4/31" && two.hosts == ["10.0.0.4", "10.0.0.5"])
        #expect(one.subnet == "10.0.0.5/32" && one.hosts == ["10.0.0.5"])
    }

    /// A /20 is the most a sweep takes: 4,094 addresses.
    @Test func sweepsUpToASlash20() throws {
        let swept = try Scanner.sweepHosts("172.16.20.30/20")
        #expect(swept.subnet == "172.16.16.0/20")
        #expect(swept.hosts.count == 4094 && swept.hosts.first == "172.16.16.1" && swept.hosts.last == "172.16.31.254")
        #expect(Self.refusal("172.16.20.30/19") == "too large")
        #expect(Self.refusal("10.0.0.0/0") == "too large")
    }

    /// Only private and link-local ranges, as SpeakerAPI.validate accepts.
    @Test(arguments: ["8.8.8.8/32", "100.64.0.0/24", "127.0.0.1/32", "172.32.0.0/24", "192.169.0.0/24"])
    func refusesASubnetThatIsNotPrivate(_ cidr: String) {
        #expect(Self.refusal(cidr) == "not private")
    }

    @Test(arguments: ["", "192.168.1.0", "192.168.1.0/", "192.168.1/24", "192.168.1.256/24", "192.168.1.0/33",
                      "192.168.1.0/-1", "192.168.1.0/24/24", "router/24"])
    func refusesWhatIsNotASubnet(_ cidr: String) {
        #expect(Self.refusal(cidr) == "not a subnet")
    }

    /// A port bound on 127.0.0.1 that nothing listens on: a connect to it is never answered, as one to an empty
    /// address on the network.
    final class SilentPort {
        let port: UInt16
        private let fd: Int32

        init() throws {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EMFILE) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
            }
            guard bound else { close(fd); throw POSIXError(.EADDRNOTAVAIL) }
            self.fd = fd
            port = UInt16(bigEndian: addr.sin_port)
        }

        deinit { close(fd) }
    }

    /// What one batch reported.
    final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Bool] = []
        var all: [Bool] { lock.withLock { answers } }
        func add(_ answered: Bool) { lock.withLock { answers.append(answered) } }
    }

    /// One batch of a sweep: what it reported and when it ended.
    private static func batch(_ hosts: [String], port: UInt16, timeout: Double) async -> (answers: [Bool], ended: Date) {
        let results = Results()
        await Scanner.connectSweep(hosts, port: port, timeout: timeout) { _, answered in results.add(answered) }
        return (results.all, Date())
    }

    /// What a whole sweep reported, in short: "start 4", "progress 1", "identify 0", "done 0 4 0" (found, addresses,
    /// open), and how many addresses its progress reported closed.
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        private var closedCount = 0
        var all: [String] { lock.withLock { seen } }
        var closed: Int { lock.withLock { closedCount } }

        func add(_ event: ScanEvent) {
            lock.withLock {
                switch event {
                case let .start(_, hosts): seen.append("start \(hosts)")
                case let .open(_, done): seen.append("open \(done)")
                case let .progress(done, _, closed, _): seen.append("progress \(done)"); closedCount += closed.count
                case let .identify(hosts, _): seen.append("identify \(hosts.count)")
                case .found: seen.append("found")
                case .other: seen.append("other")
                case let .done(_, found, hosts, open, _): seen.append("done \(found.count) \(hosts) \(open)")
                }
            }
        }
    }

    /// Presses Stop on a sweep from one of its own events, so that it lands at a known moment of a batch.
    final class StopButton: @unchecked Sendable {
        private let lock = NSLock()
        private var sweep: Task<Void, Error>?
        private var pressed = false

        func attach(_ task: Task<Void, Error>) {
            if lock.withLock({ sweep = task; return pressed }) { task.cancel() }
        }

        func press() {
            lock.withLock { pressed = true; return sweep }?.cancel()
        }
    }

    private static func stopped(_ outcome: Result<Void, Error>) -> Bool {
        if case .failure(let error) = outcome { return error is CancellationError }
        return false
    }

    private static func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    /// Two sweeps at once take turns, a batch at a time, as when the full panel scans while the app does: each
    /// batch holds its sockets for up to the port timeout, and two batches can pass the files a process may open.
    @Test func sweepsTakeTurns() async throws {
        let silent = try SilentPort()
        let hosts = Array(repeating: "127.0.0.1", count: 8)
        let timeout = 0.5
        let port = silent.port
        let started = Date()
        let one = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        let other = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        let (a, b) = (await one.value, await other.value)
        withExtendedLifetime(silent) {}
        // Each reports every address, none of them open.
        #expect(a.answers == Array(repeating: false, count: hosts.count))
        #expect(b.answers == Array(repeating: false, count: hosts.count))
        // The second batch started when the first had ended, so it ended a whole timeout later.
        #expect(abs(a.ended.timeIntervalSince(b.ended)) >= timeout * 0.8)
        // And a batch ends at its timeout: the two take about two timeouts in all.
        #expect(max(a.ended, b.ended).timeIntervalSince(started) < timeout * 2 + 1)
    }

    /// A sweep stopped while its batch waits for the other sweep's batch sends no connect after Stop: its batch
    /// reports nothing and ends with the one it waited for, not a whole timeout later.
    @Test func connectsNothingOnceStopped() async throws {
        let silent = try SilentPort()
        let hosts = Array(repeating: "127.0.0.1", count: 8)
        let timeout = 0.5
        let port = silent.port
        let running = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let stopped = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        try await Task.sleep(nanoseconds: 100_000_000)
        stopped.cancel()
        let (a, b) = (await running.value, await stopped.value)
        withExtendedLifetime(silent) {}
        #expect(a.answers == Array(repeating: false, count: hosts.count))
        #expect(b.answers.isEmpty)
        #expect(b.ended.timeIntervalSince(a.ended) < 0.1)
    }

    /// A sweep nobody stops reports every address once, then what it found.
    @Test func reportsEveryAddress() async throws {
        let silent = try SilentPort()
        let events = Events()
        try await Scanner.scan(["127.0.0.1", "127.0.0.1"], of: "127.0.0.1/32", port: silent.port) { events.add($0) }
        withExtendedLifetime(silent) {}
        #expect(events.all.first == "start 2" && Array(events.all.suffix(2)) == ["identify 0", "done 0 2 0"], "\(events.all)")
        #expect(events.closed == 2)
    }

    /// A sweep stopped while its batch waits for the other sweep's batch ends as stopped, with no address tried. It
    /// does not go on to report the sweep as done with nothing open, which would say that every address was tried.
    @Test func endsAsStoppedWhileItsBatchWaits() async throws {
        let silent = try SilentPort()
        let port = silent.port
        let other = Task { await Self.batch(["127.0.0.1"], port: port, timeout: 1.5) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let events = Events()
        let sweep = Task { try await Scanner.scan(["127.0.0.1", "127.0.0.1"], of: "127.0.0.1/32", port: port) { events.add($0) } }
        // The batch goes into the queue right after the start event.
        #expect(await Self.waitUntil { !events.all.isEmpty })
        try await Task.sleep(nanoseconds: 100_000_000)
        sweep.cancel()
        let outcome = await sweep.result
        _ = await other.value
        withExtendedLifetime(silent) {}
        #expect(Self.stopped(outcome), "\(outcome)")
        #expect(events.all == ["start 2"])
    }

    /// A sweep stopped while its batch runs ends as stopped once that batch is over, and its last progress counts
    /// every address the batch tried: "Stopped after" says how many. Stop is pressed as the batch reports its first.
    @Test func endsAsStoppedAfterTheBatchItWasStoppedIn() async throws {
        let silent = try SilentPort()
        let hosts = Array(repeating: "127.0.0.1", count: 4)
        let port = silent.port
        let events = Events()
        let stop = StopButton()
        let sweep = Task {
            try await Scanner.scan(hosts, of: "127.0.0.1/32", port: port) { event in
                events.add(event)
                if case .progress = event { stop.press() }
            }
        }
        stop.attach(sweep)
        let outcome = await sweep.result
        withExtendedLifetime(silent) {}
        #expect(Self.stopped(outcome), "\(outcome)")
        #expect(events.all.first == "start 4" && events.all.last == "progress \(hosts.count)", "\(events.all)")
        #expect(!events.all.contains { $0.hasPrefix("identify") || $0.hasPrefix("done") }, "\(events.all)")
        #expect(events.closed == hosts.count)
    }

    /// A port that something listens on is reported open, at once.
    @Test func reportsAnOpenPort() async throws {
        let listener = try await TestListener()
        let started = Date()
        let open = await Self.batch(["127.0.0.1"], port: listener.port, timeout: 2)
        withExtendedLifetime(listener) {}
        #expect(open.answers == [true])
        #expect(open.ended.timeIntervalSince(started) < 1)
    }

    /// A port that nothing is bound to refuses the connection: it is reported closed at once, not at the timeout.
    @Test func reportsARefusedPortAtOnce() async throws {
        let port = try Self.freePort()
        let started = Date()
        let refused = await Self.batch(["127.0.0.1"], port: port, timeout: 2)
        #expect(refused.answers == [false])
        #expect(refused.ended.timeIntervalSince(started) < 1)
    }

    /// A loopback port that was free a moment ago.
    private static func freePort() throws -> UInt16 {
        let silent = try SilentPort()
        return silent.port
    }
}
