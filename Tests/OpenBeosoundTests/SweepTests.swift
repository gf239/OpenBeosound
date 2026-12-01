import Darwin
import Foundation
import Testing
@testable import OpenBeosound

/// The connect batches of the network scan, on loopback only. One test at a time: every batch in the process
/// takes its turn on one queue.
@Suite(.serialized) struct SweepTests {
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

    /// Two sweeps at once take turns, a batch at a time, as when the full panel scans while the app does: each
    /// batch holds its sockets for up to the port timeout, and two batches can pass the files a process may open.
    @Test func sweepsTakeTurns() async throws {
        let silent = try SilentPort()
        let hosts = Array(repeating: "127.0.0.1", count: 8)
        let timeout = 0.5
        let port = silent.port
        let one = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        let other = Task { await Self.batch(hosts, port: port, timeout: timeout) }
        let (a, b) = (await one.value, await other.value)
        withExtendedLifetime(silent) {}
        // Each reports every address, none of them open.
        #expect(a.answers == Array(repeating: false, count: hosts.count))
        #expect(b.answers == Array(repeating: false, count: hosts.count))
        // The second batch started when the first had ended, so it ended a whole timeout later.
        #expect(abs(a.ended.timeIntervalSince(b.ended)) >= timeout * 0.8)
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
}
