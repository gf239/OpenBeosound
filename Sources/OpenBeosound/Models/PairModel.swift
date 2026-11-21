import AppKit
import Combine
import Foundation

/// The state behind the native Control mode: what the speakers are doing right now, and every write
/// the simple UI can make. Writes are never shown as applied until the speaker reports the value back.
@MainActor
final class PairModel: ObservableObject {
    static let shared = PairModel()

    enum Side { case left, right, unknown }
    enum Role { case primary, secondary, standalone }

    struct Speaker: Identifiable {
        var id: String { base }
        let base: String
        var name: String = ""
        var side: Side = .unknown
        var role: Role = .standalone
        var online: Bool = false
        var status: String = "…"
        var volume: Int = 0
        var muted: Bool = false
        var bass: Int = 0
        var treble: Int = 0
        var directivity: String = "narrow"
        var loudness: Bool = false
        var toneX: Double = 0
        var toneY: Double = 0
        var source: String = ""
        var track: String = ""
        var modeName: String = ""
        var lastCheck: Date?
        var lastOnline: Date?
        var failures: Int = 0        // consecutive failed probes, so a cold start does not shout OFFLINE
    }

    @Published private(set) var speakers: [Speaker] = []
    @Published private(set) var pairName: String?
    @Published private(set) var linkQuality: String = ""
    @Published private(set) var linkDetail: String = ""
    @Published private(set) var modes: [(id: Int, name: String)] = []
    @Published private(set) var activeModeID: Int?
    @Published var apply: [String: ApplyState] = [:]

    /// Where the speakers download test clips from, e.g. "http://192.168.1.10:8790/static". Set by the app at launch.
    var mediaBase: String?

    var primary: Speaker? { speakers.first { $0.role == .primary } ?? speakers.first { $0.online } }
    var isPair: Bool { pairName != nil }

    private var loop: Task<Void, Never>?
    private var tick = 0
    /// The most recent write task per control key, so a second click on the same control (e.g. a
    /// double-tap on mute) cancels the first instead of racing it — without this, toggleMute() could
    /// read the same stale `muted` value twice and send the same value twice instead of toggling.
    private var inflight: [String: Task<Void, Never>] = [:]
    /// Bases discovered through a primary's proxy; they are not saved to Settings because they only
    /// exist while the pair does.
    private var proxyBases: [String] = []
    /// True once the topology was read while a speaker answered; cleared when none does, so the pair
    /// is read on the very tick a speaker comes back rather than up to four ticks later.
    private var topologyFresh = false

    // — lifecycle ————————————————————————————————————————————————

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                await self?.refresh()
                let settled = await MainActor.run { self?.speakers.contains { $0.online } ?? false }
                attempt += 1
                let seconds: Double
                if settled {
                    seconds = await MainActor.run { Settings.shared.healthIntervalSeconds }
                } else {
                    seconds = attempt < 6 ? 1.5 : await MainActor.run { Settings.shared.healthIntervalSeconds }
                }
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil }

    func refreshNow() { Task { await refresh() } }

    // — polling ————————————————————————————————————————————————

    private var refreshing = false
    private var refreshAgain = false

    /// Coalesces overlapping callers (the polling loop, refreshNow(), and every successful write's
    /// post-write refresh all call this independently): without this guard, two probe rounds in flight
    /// at once race on `speakers`/`proxyBases`/`pairName`, and whichever happens to finish last wins —
    /// even when it started first and is answering with older data.
    private func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        repeat {
            refreshAgain = false
            await performRefresh()
        } while refreshAgain
        refreshing = false
    }

    private func performRefresh() async {
        // A proxied secondary exists only through its primary: when the primary is removed, so is it.
        proxyBases.removeAll { !Settings.shared.speakers.contains(SpeakerAPI.host(of: $0)) }
        let bases = Settings.shared.speakers + proxyBases.filter { !Settings.shared.speakers.contains($0) }
        guard !bases.isEmpty else {
            speakers = []; pairName = nil; linkQuality = ""; linkDetail = ""; topologyFresh = false
            return
        }
        tick += 1

        var found: [Speaker] = []
        await withTaskGroup(of: Speaker.self) { group in
            for base in bases {
                let previous = speakers.first { $0.base == base }
                group.addTask { await Self.probe(base: base, previous: previous) }
            }
            for await s in group { found.append(s) }
        }

        // Topology and the mode list change rarely, so they are read every fourth tick — but always on
        // the tick a speaker becomes reachable, or a cold start shows no pair for up to 20 s.
        let anyOnline = found.contains { $0.online }
        let slow = tick % 4 == 1 || (anyOnline && !topologyFresh)
        if slow {
            await readTopology(into: &found)
            topologyFresh = anyOnline
        } else {
            carryTopology(into: &found)
        }
        if !anyOnline { topologyFresh = false }
        // Log the transitions only: a line every five seconds would bury anything worth reading.
        for speaker in found {
            let previous = speakers.first { $0.base == speaker.base }
            if previous?.online != speaker.online, speaker.online || speaker.status == "OFFLINE" {
                AppLog.shared.add("\(speaker.name) [\(speaker.base)]: \(speaker.online ? "online" : "offline")",
                                  speaker.online ? .good : .warn)
            } else if let previous, previous.status != speaker.status, speaker.online {
                AppLog.shared.add("\(speaker.name): \(previous.status) → \(speaker.status)")
            }
        }
        speakers = order(found)
        if slow { await readModes() }
    }

    /// One speaker's live state. Runs off the main actor: it is pure networking plus parsing.
    private nonisolated static func probe(base: String, previous: Speaker?) async -> Speaker {
        var s = previous ?? Speaker(base: base)
        if s.name.isEmpty { s.name = base }          // an unreachable speaker still shows its address
        s.lastCheck = Date()
        guard let raw = try? await SpeakerAPI.json(base: base, path: "state", timeout: 3),
              let st = raw as? [String: Any] else {
            s.online = false
            s.failures += 1
            // The first request after launch is refused while macOS evaluates the local network
            // permission, so one failure is not yet evidence that a speaker is gone.
            s.status = (s.lastOnline != nil || s.failures >= 2) ? "OFFLINE" : "CHECKING"
            return s
        }
        s.online = true
        s.failures = 0
        s.lastOnline = Date()

        let sound = st["soundSettings"] as? [String: Any] ?? [:]
        let adj = sound["adjustments"] as? [String: Any] ?? [:]
        let tone = sound["toneTouch"] as? [String: Any] ?? [:]
        let vol = st["volume"] as? [String: Any] ?? [:]
        let playback = st["playback"] as? [String: Any] ?? [:]
        let metadata = playback["metadata"] as? [String: Any] ?? [:]

        s.volume = ((vol["level"] as? [String: Any])?["level"] as? Int) ?? s.volume
        s.muted = ((vol["muted"] as? [String: Any])?["muted"] as? Bool) ?? false
        s.bass = adj["bass"] as? Int ?? s.bass
        s.treble = adj["treble"] as? Int ?? s.treble
        s.directivity = adj["directivity"] as? String ?? s.directivity
        s.loudness = adj["loudness"] as? Bool ?? s.loudness
        s.toneX = (tone["x"] as? NSNumber)?.doubleValue ?? s.toneX
        s.toneY = (tone["y"] as? NSNumber)?.doubleValue ?? s.toneY
        s.source = (st["source"] as? [String: Any])?["name"] as? String ?? ""
        let title = metadata["title"] as? String ?? ""
        let artist = metadata["artistName"] as? String ?? ""
        s.track = title.isEmpty ? "" : (artist.isEmpty || artist == title ? title : "\(artist) — \(title)")
        s.status = statusWord(st)

        if s.name.isEmpty || s.name == base {
            if let me = try? await SpeakerAPI.json(base: base, path: "beolink/self", timeout: 3) as? [String: Any],
               let n = me["friendlyName"] as? String, !n.isEmpty {
                s.name = n
            } else if s.name.isEmpty {
                s.name = base
            }
        }
        return s
    }

    /// The panel's one-word status, kept identical here so both modes say the same thing about a speaker.
    private nonisolated static func statusWord(_ st: [String: Any]) -> String {
        let system = (st["systemState"] as? String) ?? ((st["systemState"] as? [String: Any])?["value"] as? String) ?? ""
        switch system {
        case "roomCompensation": return "CALIBRATING"
        case "updating", "softwareUpdate": return "UPDATING"
        case "diagnostics": return "DIAGNOSING"
        case "error": return "ERROR"
        case "booting", "starting": return "BOOTING"
        default: break
        }
        let power = ((st["powerState"] as? [String: Any])?["value"] as? String) ?? ""
        if power.lowercased().contains("standby") { return "STANDBY" }
        if ((st["volume"] as? [String: Any])?["muted"] as? [String: Any])?["muted"] as? Bool == true { return "MUTED" }
        let play = ((st["playback"] as? [String: Any])?["state"] as? [String: Any])?["value"] as? String ?? ""
        switch play {
        case "started": return "PLAYING"
        case "paused": return "PAUSED"
        default: return "IDLE"
        }
    }

    // — stereo pair topology ————————————————————————————————————————

    private func readTopology(into list: inout [Speaker]) async {
        var name: String?
        var quality = ""
        var detail = ""
        var discovered: [String] = []
        // Whether any association call actually completed this pass — every speaker being briefly
        // offline (a Wi-Fi hiccup, sleep/wake) must not be read as "the pair was dissolved": that would
        // clear pairName/linkQuality and log a false "no stereo pair" for a pair that is still configured
        // and about to reconnect.
        var answered = false

        for i in list.indices where list[i].online && !list[i].base.contains("/proxy/") {
            let base = list[i].base
            guard let assoc = try? await SpeakerAPI.json(base: base, path: "speakerlink/association", timeout: 4) as? [String: Any] else { continue }
            answered = true
            let type = assoc["type"] as? String ?? "standalone"
            guard type != "standalone" else { list[i].role = .standalone; list[i].side = .unknown; continue }

            // On the primary the association carries both channels; a secondary only reports {"type":"secondary"}.
            if let prim = assoc["primary"] as? [String: Any] {
                list[i].role = .primary
                list[i].side = side(of: prim["channel"] as? String)
                name = assoc["name"] as? String
                if let sec = assoc["secondary"] as? [String: Any], let serial = sec["serialNumber"] as? String {
                    let proxy = "\(SpeakerAPI.host(of: base))/proxy/\(serial)"
                    discovered.append(proxy)
                    if let j = list.firstIndex(where: { $0.base == proxy }) {
                        list[j].role = .secondary
                        list[j].side = side(of: sec["channel"] as? String)
                    }
                }
                (quality, detail) = await linkHealth(primary: base)
            } else {
                list[i].role = .secondary
                list[i].side = .unknown
            }
        }

        guard answered else { return }   // nobody answered this pass — leave the last known topology alone

        // A secondary reachable only through the primary appears as a new base on the next cycle; force
        // that next cycle to re-read topology immediately (instead of waiting for the every-4th-tick
        // schedule) so it does not sit mislabelled as standalone/unknown-side for up to three ticks.
        let newlyDiscovered = discovered.contains { base in !list.contains { $0.base == base } }
        for b in discovered where !proxyBases.contains(b) { proxyBases.append(b) }
        proxyBases.removeAll { b in
            !discovered.contains(b) && !(list.first { $0.base == b }?.online ?? false)
        }
        if newlyDiscovered { topologyFresh = false }
        if name != pairName {
            AppLog.shared.add(name.map { "stereo pair “\($0)” detected" } ?? "no stereo pair", name == nil ? .warn : .good)
        }
        pairName = name
        linkQuality = quality
        linkDetail = detail
    }

    /// Keeps the roles and sides from the previous cycle on the ticks that skip the topology read.
    private func carryTopology(into list: inout [Speaker]) {
        for i in list.indices {
            if let old = speakers.first(where: { $0.base == list[i].base }) {
                list[i].role = old.role
                list[i].side = old.side
            }
        }
    }

    private func side(of channel: String?) -> Side {
        switch channel { case "left": return .left; case "right": return .right; default: return .unknown }
    }

    /// One short sentence about the link, from the primary's own view of its secondary.
    private func linkHealth(primary base: String) async -> (String, String) {
        guard let st = try? await SpeakerAPI.json(base: base, path: "speakerlink/status", timeout: 4) as? [String: Any],
              let peers = st["speakers"] as? [[String: Any]], let peer = peers.first else {
            return ("DOWN", "the primary reports no secondary")
        }
        let health = peer["health"] as? String ?? "unknown"
        switch health {
        case "good":    return ("EXCELLENT", "link healthy")
        case "warning": return ("FAIR", "the primary reports a warning on the link")
        case "bad":     return ("POOR", "the primary reports the link as bad")
        default:        return ("GOOD", "link up, health not reported yet (\(health))")
        }
    }

    /// Left on the left, right on the right, whatever order the speakers were added in.
    private func order(_ list: [Speaker]) -> [Speaker] {
        list.sorted { a, b in
            func rank(_ s: Speaker) -> Int {
                switch s.side { case .left: return 0; case .unknown: return 1; case .right: return 2 }
            }
            return rank(a) == rank(b) ? a.base < b.base : rank(a) < rank(b)
        }
    }

    private func readModes() async {
        guard let p = primary, p.online else { modes = []; activeModeID = nil; return }
        if let list = try? await SpeakerAPI.json(base: p.base, path: "sound/listening-modes", timeout: 5) as? [[String: Any]] {
            modes = list.compactMap { m in
                guard let id = m["id"] as? Int, let n = m["name"] as? String else { return nil }
                return (id: id, name: n)
            }
        }
        if let active = try? await SpeakerAPI.json(base: p.base, path: "sound/listening-modes/active", timeout: 4) as? [String: Any] {
            activeModeID = active["id"] as? Int
            if let id = activeModeID, let m = modes.first(where: { $0.id == id }),
               let i = speakers.firstIndex(where: { $0.base == p.base }) {
                speakers[i].modeName = m.name
            }
        } else {
            // A failed read must not leave a mode selected that may no longer be active — e.g. after a
            // change made on the speaker itself or via the web panel while this read timed out.
            activeModeID = nil
        }
    }

    // — verified writes ————————————————————————————————————————————

    /// Sends one write and reads the value back until the speaker reports it. Returns nil on success
    /// or a message describing what went wrong; the caller owns the badge.
    private func performWrite<T: Equatable>(base: String, method: String, path: String,
                                            body: [String: Any]?, expected: T,
                                            readBack: @escaping (String) async throws -> T?) async -> String? {
        let generation = RequestRegistry.shared.generation
        do {
            let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            try await SpeakerAPI.send(base: base, method: method, path: path, body: data,
                                      timeout: Settings.shared.requestTimeoutSeconds)
        } catch {
            let message = (error as? APIError)?.message ?? error.localizedDescription
            AppLog.shared.add("\(base) \(method) \(path): \(message)", .error)
            return message
        }
        var lastReadError: String?
        for delay in [0.5, 1.2, 2.5, 4.0] {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled || generation != RequestRegistry.shared.generation { return "cancelled" }
            do {
                if let actual = try await readBack(base), actual == expected { return nil }
            } catch {
                // Keep going — the speaker may just be slow — but remember the error so a run that never
                // once got a real answer says so, instead of implying the speaker rejected the value.
                lastReadError = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
        if let lastReadError { return "could not verify: \(lastReadError)" }
        return "the speaker did not report the new value"
    }

    /// One write to one speaker, with its own badge.
    private func write<T: Equatable>(key: String, base: String, method: String, path: String,
                                     body: [String: Any]?, expected: T,
                                     readBack: @escaping (String) async throws -> T?) {
        // Cancelling (not queuing behind) a same-key write in flight is what makes toggleMute() safe to
        // double-click: the stale first write's eventual result can no longer overwrite the new one.
        inflight[key]?.cancel()
        let generation = RequestRegistry.shared.generation
        apply[key] = .sending("sending…")
        let task = Task { [weak self] in
            guard let self else { return }
            let failure = await self.performWrite(base: base, method: method, path: path,
                                                  body: body, expected: expected, readBack: readBack)
            guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
            self.apply[key] = failure.map { ApplyState.failed($0) } ?? .applied(Date())
            if failure == nil { await self.refresh() }
        }
        inflight[key] = task
        // Track the real task, not a wrapper: Reset must actually cancel the write in flight.
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    private nonisolated func readState(_ base: String, _ pick: @escaping ([String: Any]) -> Any?) async throws -> Any? {
        guard let st = try await SpeakerAPI.json(base: base, path: "state", timeout: 6) as? [String: Any] else { return nil }
        return pick(st)
    }

    private func adjustment(_ name: String) -> (String) async throws -> Int? {
        { base in
            let v = try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?[name]
            }
            return v as? Int
        }
    }

    // — the controls the simple mode offers ————————————————————————————

    func setVolume(_ v: Int) {
        guard let p = primary else { apply["volume"] = .failed("no speaker is reachable"); return }
        write(key: "volume", base: p.base, method: "PUT", path: "sound/volume/level",
              body: ["level": v], expected: v) { base in
            try await self.readState(base) { st in
                ((st["volume"] as? [String: Any])?["level"] as? [String: Any])?["level"]
            } as? Int
        }
    }

    func toggleMute() {
        guard let p = primary else { apply["mute"] = .failed("no speaker is reachable"); return }
        let want = !p.muted
        write(key: "mute", base: p.base, method: "PUT", path: "sound/volume/mute",
              body: ["muted": want], expected: want) { base in
            try await self.readState(base) { st in
                ((st["volume"] as? [String: Any])?["muted"] as? [String: Any])?["muted"]
            } as? Bool
        }
    }

    func setBass(_ v: Int) { onBoth(key: "bass", path: "sound/settings/adjustments/bass", value: v, read: adjustment("bass")) }
    func setTreble(_ v: Int) { onBoth(key: "treble", path: "sound/settings/adjustments/treble", value: v, read: adjustment("treble")) }

    func setDirectivity(_ v: String) {
        onBoth(key: "directivity", path: "sound/settings/adjustments/directivity", value: v) { base in
            try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?["directivity"]
            } as? String
        }
    }

    func setLoudness(_ on: Bool) {
        onBoth(key: "loudness", path: "sound/settings/adjustments/loudness", value: on) { base in
            try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?["loudness"]
            } as? Bool
        }
    }

    /// Beosonic is not mirrored across a pair by the speakers themselves (verified against the hardware),
    /// so the app writes it to every speaker and verifies each one.
    func setTone(x: Double, y: Double) {
        let rx = (x * 100).rounded() / 100, ry = (y * 100).rounded() / 100
        let targets = speakers.filter(\.online)
        guard !targets.isEmpty else {
            apply["tone"] = .failed("no speaker is reachable")
            return
        }
        let generation = RequestRegistry.shared.generation
        apply["tone"] = .sending("sending…")
        // A newer position supersedes this one: dragging the pad must not end in a stale "mismatch".
        inflight["tone"]?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            for speaker in targets {
                let failure = await self.performWrite(base: speaker.base, method: "PUT", path: "sound/settings/toneTouch",
                                                      body: ["x": rx, "y": ry], expected: true) { base in
                    let tone = try await self.readState(base) { st in
                        (st["soundSettings"] as? [String: Any])?["toneTouch"]
                    } as? [String: Any]
                    guard let gx = (tone?["x"] as? NSNumber)?.doubleValue,
                          let gy = (tone?["y"] as? NSNumber)?.doubleValue else { return nil }
                    // The speaker stores 0.4 as 0.4000000059604645, so compare with a tolerance.
                    return abs(gx - rx) <= 0.011 && abs(gy - ry) <= 0.011
                }
                if let failure { failures.append("\(speaker.name): \(failure)") }
            }
            guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
            self.apply["tone"] = failures.isEmpty ? .applied(Date()) : .failed(failures.joined(separator: " · "))
            if failures.isEmpty { await self.refresh() }
        }
        inflight["tone"] = task
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    /// One write applied to every online speaker of the pair, reported under a single badge.
    /// A failure anywhere is a failure: the badge never says "applied" while one speaker refused.
    private func onBoth<T: Equatable>(key: String, path: String, value: T,
                                      read: @escaping (String) async throws -> T?) {
        let targets = speakers.filter(\.online)
        guard !targets.isEmpty else {
            apply[key] = .failed("no speaker is reachable")
            return
        }
        let generation = RequestRegistry.shared.generation
        apply[key] = .sending("sending…")
        inflight[key]?.cancel()          // the newest value of this control is the one that counts
        let task = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            for speaker in targets {
                guard !Task.isCancelled else { return }
                let failure = await self.performWrite(base: speaker.base, method: "PUT", path: path,
                                                      body: ["value": value], expected: value, readBack: read)
                if let failure { failures.append("\(speaker.name): \(failure)") }
            }
            guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
            self.apply[key] = failures.isEmpty ? .applied(Date()) : .failed(failures.joined(separator: " · "))
            if failures.isEmpty { await self.refresh() }
        }
        inflight[key] = task
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    func activateMode(_ id: Int) {
        guard let p = primary else { apply["mode"] = .failed("no speaker is reachable"); return }
        write(key: "mode", base: p.base, method: "POST", path: "sound/listening-modes/\(id)/activate",
              body: nil, expected: id) { base in
            guard let a = try await SpeakerAPI.json(base: base, path: "sound/listening-modes/active", timeout: 6) as? [String: Any] else { return nil }
            return a["id"] as? Int
        }
    }

    /// Transport has no state to read back beyond the playback state itself, which the next poll picks up.
    /// Route and verification mirror the web panel exactly (web/index.html's `[data-cmd]` handler):
    /// the route is playback/command/<cmd>, and only play/pause/stop have a well-defined resulting
    /// playback state to poll for — skip/prev do not change it, so there is nothing to verify.
    func transport(_ command: String) {
        guard let p = primary else { apply["transport"] = .failed("no speaker is reachable"); return }
        let expect: String?
        switch command {
        case "play": expect = "started"
        case "pause": expect = "paused"
        case "stop": expect = "stopped"
        default: expect = nil
        }
        guard let expect else {
            fireAndForget(key: "transport", base: p.base, method: "POST", path: "playback/command/\(command)")
            return
        }
        write(key: "transport", base: p.base, method: "POST", path: "playback/command/\(command)",
              body: nil, expected: expect) { base in
            try await self.readState(base) { st in
                ((st["playback"] as? [String: Any])?["state"] as? [String: Any])?["value"]
            } as? String
        }
    }

    /// A write with nothing meaningful to read back: mark applied once the speaker accepts the request.
    private func fireAndForget(key: String, base: String, method: String, path: String) {
        inflight[key]?.cancel()
        let generation = RequestRegistry.shared.generation
        apply[key] = .sending("sending…")
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await SpeakerAPI.send(base: base, method: method, path: path,
                                          timeout: Settings.shared.requestTimeoutSeconds)
            } catch {
                guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
                self.apply[key] = .failed((error as? APIError)?.message ?? error.localizedDescription)
                return
            }
            guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
            self.apply[key] = .applied(Date())
            await self.refresh()
        }
        inflight[key] = task
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    func standby() {
        guard let p = primary else { apply["standby"] = .failed("no speaker is reachable"); return }
        write(key: "standby", base: p.base, method: "PUT", path: "state/standby",
              body: nil, expected: true) { base in
            let v = try await self.readState(base) { st in
                (st["powerState"] as? [String: Any])?["value"]
            } as? String
            return v?.lowercased().contains("standby")
        }
    }

    // — test sounds ————————————————————————————————————————————————

    enum TestSound { case left, right, both }

    /// Overlays play only on the speaker they are sent to, so each test goes to the speaker of that
    /// side; the proof it worked is the speaker fetching the file from our media listener.
    func playTest(_ which: TestSound) {
        guard let media = mediaBase else {
            apply["test"] = .failed("test sounds are unavailable: the media listener is off")
            return
        }
        let targets: [Speaker]
        let file: String
        switch which {
        // No fallback to the primary: falling back would silently play "Left"/"Right" on whichever
        // speaker happens to be primary when neither speaker's side is known yet (e.g. right after a
        // new proxied secondary is discovered, before topology assigns it a side) — the empty-targets
        // guard below then correctly reports the test as not runnable instead of playing on the wrong one.
        case .left:  targets = speakers.first { $0.side == .left }.map { [$0] } ?? []; file = "word-left-mono.wav"
        case .right: targets = speakers.first { $0.side == .right }.map { [$0] } ?? []; file = "word-right-mono.wav"
        case .both:  targets = speakers.filter(\.online); file = "speaker-a.wav"
        }
        guard !targets.isEmpty, targets.allSatisfy(\.online) else {
            apply["test"] = .failed("that speaker is not reachable")
            return
        }
        apply["test"] = .sending("sending…")
        let since = Date().timeIntervalSince1970 * 1000 - 1000
        let volume = Settings.shared.testVolume
        // Tracked like every other write, so Reset cancels it and it cannot repaint the badge afterwards.
        let generation = RequestRegistry.shared.generation
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                for t in targets {
                    let body = try JSONSerialization.data(withJSONObject: [
                        "uri": ["location": "\(media)/\(file)"], "volumeAbsolute": volume,
                    ])
                    try await SpeakerAPI.send(base: t.base, method: "POST", path: "overlay/play", body: body, timeout: 30)
                }
            } catch {
                guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
                self.apply["test"] = .failed((error as? APIError)?.message ?? error.localizedDescription)
                return
            }
            guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
            self.apply["test"] = .verifying
            for delay in [1.2, 3.0, 6.0, 10.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, generation == RequestRegistry.shared.generation else { return }
                // Distinct speakers, not raw fetch count: a single speaker's HEAD probe plus its GET
                // otherwise satisfies a two-speaker ".both" test on its own.
                let fetched = MediaLog.shared.since(since).filter { $0.path.hasSuffix("/" + file) && $0.status < 400 }
                if Set(fetched.map(\.remote)).count >= targets.count {
                    self.apply["test"] = .applied(Date())
                    return
                }
            }
            self.apply["test"] = .failed("accepted, but the speaker did not fetch the clip")
        }
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    /// Cancels every in-flight request and clears the badges — the native twin of the panel's Reset.
    func reset() {
        let n = RequestRegistry.shared.cancelAll()
        apply.removeAll()
        AppLog.shared.add("Reset: cancelled \(n) request(s)", .warn)
        refreshNow()
    }
}

#if PREVIEW
// Only the offscreen render harness compiles this: it has no speakers to poll.
extension PairModel {
    func preview(speakers: [Speaker], pairName: String?) {
        self.speakers = speakers
        self.pairName = pairName
    }
}
#endif
