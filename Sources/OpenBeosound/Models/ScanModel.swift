import Combine
import Foundation

/// The subnet sweep as the Settings window sees it: progress while it runs, then everything it met.
/// Speakers whose API answers are saved the moment they turn up; everything else stays listed here,
/// silent Bang & Olufsen hardware included, because "found nothing" and "found a speaker whose API
/// is hung" call for different next steps. One sweep at a time: a second press is ignored, not doubled.
@MainActor
final class ScanModel: ObservableObject {
    static let shared = ScanModel()

    enum Phase: Equatable { case idle, sweeping, identifying, finished, stopped, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var cidr = ""
    @Published private(set) var hosts = 0
    @Published private(set) var done = 0
    @Published private(set) var open = 0
    @Published private(set) var seconds = 0.0
    @Published private(set) var found: [Found] = []
    /// Addresses this sweep saved, so a row can say "added" rather than merely "saved".
    @Published private(set) var added: [String] = []
    @Published private(set) var finishedAt: Date?

    var isRunning: Bool { phase == .sweeping || phase == .identifying }

    private var task: Task<Void, Never>?
    /// Bumped per sweep; an event from an earlier, stopped sweep is recognised and dropped.
    private var generation = 0

    func start(cidr requested: String) {
        guard !isRunning else { return }
        let wanted = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let mine = generation
        phase = .sweeping
        cidr = wanted
        hosts = 0; done = 0; open = 0; seconds = 0
        found = []; added = []; finishedAt = nil
        AppLog.shared.add("scan started on \(wanted.isEmpty ? "this Mac's subnet" : wanted)")
        task = Task { [weak self] in
            do {
                try await Scanner.scan(cidr: wanted.isEmpty ? nil : wanted) { event in
                    Task { @MainActor [weak self] in self?.apply(event, from: mine) }
                }
                self?.conclude(.finished, from: mine)
            } catch is CancellationError {
                self?.conclude(.stopped, from: mine)
            } catch {
                self?.conclude(.failed(error.localizedDescription), from: mine)
            }
        }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
    }

    private func apply(_ event: ScanEvent, from sweep: Int) {
        guard sweep == generation else { return }
        switch event {
        case let .start(c, n):
            cidr = c; hosts = n
        case let .open(_, d):
            done = d; open += 1
        case let .progress(d, o, _, s):
            done = d; open = o; seconds = s
        case let .identify(list, s):
            done = hosts; open = list.count; seconds = s
            if phase == .sweeping { phase = .identifying }
        case let .found(f, s):
            seconds = s
            if !found.contains(where: { $0.ip == f.ip }) { found.append(f) }
            if f.api == "ok", !Settings.shared.speakers.contains(f.ip) {
                // Same serial already saved under a different address (a DHCP lease change): replace
                // that entry instead of appending a second, permanently-offline one for the same device.
                if !f.serial.isEmpty,
                   let staleIP = Settings.shared.serials.first(where: { $0.value == f.serial && $0.key != f.ip })?.key,
                   Settings.shared.speakers.contains(staleIP) {
                    Settings.shared.speakers = Settings.shared.speakers.map { $0 == staleIP ? f.ip : $0 }
                    Settings.shared.serials.removeValue(forKey: staleIP)
                    Settings.shared.serials[f.ip] = f.serial
                    added.append(f.ip)
                    AppLog.shared.add("scan: \(f.name.isEmpty ? f.model : f.name) moved to \(f.ip) (was \(staleIP))", .good)
                } else {
                    Settings.shared.speakers.append(f.ip)
                    if !f.serial.isEmpty { Settings.shared.serials[f.ip] = f.serial }
                    added.append(f.ip)
                    AppLog.shared.add("scan: added \(f.name.isEmpty ? f.model : f.name) at \(f.ip)", .good)
                }
            }
        case let .other(_, _, _, s):
            seconds = s
        case let .done(c, list, n, o, s):
            cidr = c; hosts = n; done = n; open = o; seconds = s
            found = list
        }
    }

    private func conclude(_ end: Phase, from sweep: Int) {
        guard sweep == generation else { return }
        phase = end
        finishedAt = Date()
        task = nil
        switch end {
        case .finished:
            AppLog.shared.add("scan finished: \(found.count) device(s) on \(cidr), \(added.count) added — \(hosts) addresses, \(open) with port 80 open, \(seconds) s",
                              found.isEmpty ? .warn : .good)
        case .stopped:
            AppLog.shared.add("scan stopped after \(done) of \(hosts) addresses; \(found.count) device(s) so far", .warn)
        case .failed(let message):
            AppLog.shared.add("scan failed: \(message)", .error)
        default:
            break
        }
        if !added.isEmpty { PairModel.shared.refreshNow() }
    }
}

#if PREVIEW
// Only the offscreen render harness compiles this: it has no network and needs a finished sweep to draw.
extension ScanModel {
    func preview(phase: Phase, cidr: String, hosts: Int, done: Int, open: Int, seconds: Double, found: [Found], added: [String]) {
        self.phase = phase; self.cidr = cidr; self.hosts = hosts; self.done = done; self.open = open
        self.seconds = seconds; self.found = found; self.added = added; self.finishedAt = Date()
    }
}
#endif
