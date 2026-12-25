import Combine
import Foundation

/// The subnet sweep as the Settings window sees it: progress while it runs, then everything it met.
/// What a sweep saves on its own is in Selection.swift: the only speaker that a first sweep finds. Every
/// sweep also moves a saved speaker that it recognises at a new address by its serial number, and frees a
/// set-aside address where a speaker answers. Everything else stays listed here, each with Add, silent
/// Bang & Olufsen hardware included, because "found nothing" and "found a speaker whose API is hung" call
/// for different next steps. One sweep at a time: a second press is ignored, not doubled.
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
    /// True when the sweep found nothing because macOS withholds local network access.
    @Published private(set) var denied = false

    var isRunning: Bool { phase == .sweeping || phase == .identifying }

    private let settings: Settings
    private let log: (String, AppLog.Kind) -> Void

    /// The app has one model, `shared`; a test gives its own the settings and log it needs.
    init(settings: Settings? = nil, log: @escaping (String, AppLog.Kind) -> Void = { AppLog.shared.add($0, $1) }) {
        self.settings = settings ?? .shared
        self.log = log
    }

    private var task: Task<Void, Never>?
    /// Bumped per sweep; an event from an earlier, stopped sweep is recognised and dropped.
    private var generation = 0
    /// Whether this sweep may save a speaker on its own: no speaker was saved and none ever forgotten as
    /// it began (ScanPolicy.firstRun).
    private var firstRun = false

    func start(cidr requested: String) {
        guard !isRunning else { return }
        let wanted = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let mine = generation
        firstRun = ScanPolicy.firstRun(saved: settings.speakers, forgot: settings.forgotSpeaker)
        phase = .sweeping
        cidr = wanted
        hosts = 0; done = 0; open = 0; seconds = 0
        found = []; added = []; denied = false
        log("scan started on \(wanted.isEmpty ? "this Mac's subnet" : wanted)", .info)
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

    /// One event of sweep `sweep`; the sweep's task sends them, the tests send their own.
    func apply(_ event: ScanEvent, from sweep: Int) {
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
            let label = f.name.isEmpty ? f.model : f.name
            // A speaker that answers at a set-aside address is on the Wi-Fi, so the address is no secondary's.
            if let freed = ScanPolicy.frees(f, saved: settings.speakers, serials: settings.serials, setAside: settings.setAside) {
                settings.speakers = freed.speakers
                settings.serials = freed.serials
                settings.setAside = freed.setAside
                log(freed.stale ? "scan: \(f.ip) is no longer saved: \(label) answers there, not the secondary it was set aside for"
                                : "scan: \(f.ip) is no longer set aside: \(label) answers there", .info)
            }
            // Same serial already saved under a different address (a DHCP lease change): replace that
            // entry instead of appending a second, permanently-offline one for the same device.
            if let move = ScanPolicy.move(f, saved: settings.speakers, serials: settings.serials, setAside: settings.setAside) {
                settings.speakers = move.speakers
                settings.serials = move.serials
                settings.setAside = move.setAside
                added.append(f.ip)
                log("scan: \(label) moved to \(f.ip) (was \(move.from))", .good)
            }
        case let .other(_, _, _, s):
            seconds = s
        case let .done(c, list, n, o, s):
            cidr = c; hosts = n; done = n; open = o; seconds = s
            found = list
            // A first sweep saves what it found only when that is one speaker or one stereo pair: with
            // more, which of them are the user's is theirs to say, with Add. Nothing may have been saved
            // or forgotten meanwhile.
            guard firstRun, ScanPolicy.firstRun(saved: settings.speakers, forgot: settings.forgotSpeaker) else { break }
            if let only = ScanPolicy.onlySpeaker(list) {
                settings.speakers = [only.ip]
                if !only.serial.isEmpty { settings.serials[only.ip] = only.serial }
                added.append(only.ip)
                log("scan: added \(only.name.isEmpty ? only.model : only.name) at \(only.ip)", .good)
            } else if list.contains(where: { $0.api == "ok" }) {
                log("scan: \(list.filter { $0.api == "ok" }.count) speakers answered; none is saved until one is added in Settings › Speakers", .warn)
            }
        }
    }

    private func conclude(_ end: Phase, from sweep: Int) {
        guard sweep == generation else { return }
        denied = found.isEmpty && open == 0 && LocalNetwork.sweepWasDenied
        phase = end
        task = nil
        if denied { log(LocalNetwork.explanation, .warn) }
        switch end {
        case .finished:
            log("scan finished: \(Self.count(found.count, "device", "devices")) on \(cidr), \(added.count) added — "
                + "\(Self.count(hosts, "address", "addresses")), \(open) with port 80 open, \(seconds) s",
                found.isEmpty ? .warn : .good)
        case .stopped:
            log("scan stopped after \(done) of \(Self.count(hosts, "address", "addresses")); "
                + "\(Self.count(found.count, "device", "devices")) so far", .warn)
        case .failed(let message):
            log("scan failed: \(message)", .error)
        default:
            break
        }
        if !added.isEmpty { PairModel.shared.refreshNow() }
    }

    /// A count with its noun for the log: "1 address", "254 addresses".
    private static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
}
