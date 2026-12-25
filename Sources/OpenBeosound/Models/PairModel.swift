import Combine
import Foundation

/// The state behind the Control view: what the speakers are doing right now, and every write the
/// view can make. A setting is never shown as applied until the speaker reports the value back.
/// Which speakers the controls act on is decided in Selection.swift.
@MainActor
final class PairModel: ObservableObject {
    static let shared = PairModel()

    /// How the model reaches the speakers: SpeakerAPI and Scanner in the app, a table in the tests.
    struct Link: Sendable {
        var json: @Sendable (_ base: String, _ path: String, _ timeout: TimeInterval) async throws -> Any?
        var send: @Sendable (_ base: String, _ method: String, _ path: String, _ body: Data?, _ timeout: TimeInterval) async throws -> Void
        var serialNumber: @Sendable (_ base: String) async -> String?

        static let live = Link(
            json: { try await SpeakerAPI.json(base: $0, path: $1, timeout: $2) },
            send: { _ = try await SpeakerAPI.send(base: $0, method: $1, path: $2, body: $3, timeout: $4) },
            serialNumber: { await Scanner.serialNumber(of: $0) })
    }

    private let link: Link
    private let settings: Settings
    private let log: (String, AppLog.Kind) -> Void

    /// The app has one model, `shared`; a test gives its own the speakers, settings and log it needs.
    init(link: Link = .live, settings: Settings? = nil,
         log: @escaping (String, AppLog.Kind) -> Void = { AppLog.shared.add($0, $1) }) {
        self.link = link
        self.settings = settings ?? .shared
        self.log = log
    }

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
        var lastCheck: Date?
        var lastOnline: Date?
        var failures: Int = 0        // consecutive failed probes, so a cold start does not shout OFFLINE
    }

    /// A title or artist as the speaker reports it. A Bluetooth source with no track information
    /// sends the words "Not Provided" in its place; that is no title.
    nonisolated static func told(_ value: Any?) -> String {
        #if DEBUG
        if UICheck.wantsPictures { return "" }   // a picture for the README does not show what its maker listens to
        #endif
        let text = (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.caseInsensitiveCompare("Not Provided") == .orderedSame ? "" : text
    }

    @Published private(set) var speakers: [Speaker] = []
    @Published private(set) var pairName: String?
    @Published private(set) var linkQuality: String = ""
    @Published private(set) var linkDetail: String = ""
    @Published private(set) var modes: [(id: Int, name: String)] = []
    @Published private(set) var activeModeID: Int?
    @Published var apply: [String: ApplyState] = [:]

    /// What the user has just asked for, per control, while its write is under way. Both Control
    /// views show these instead of the last value a speaker reported, so a control stays where it
    /// was put until the speaker has answered, and the two views agree.
    struct Pending: Equatable {
        var volume: Int?
        var muted: Bool?
        var bass: Int?
        var treble: Int?
        var directivity: String?
        var loudness: Bool?
        var toneX: Double?
        var toneY: Double?
        var mode: Int?
    }
    @Published private(set) var pending = Pending()

    /// Where the speakers download test clips from, for example "http://192.168.1.10:8790/static".
    /// Kept current by AppDelegate.applyMediaBase; nil while there is no listener or no LAN address.
    var mediaBase: String?

    /// The speaker the controls act on: a pair's primary, or a single speaker (see Selection.swift).
    var lead: Speaker? { Selection.lead(of: speakers) }
    /// The lead and its proxied secondary: the tiles, and what the tone controls and Say “A” reach.
    var group: [Speaker] { Selection.group(of: lead, in: speakers) }
    /// Every other saved speaker: listed under the tiles, never written by these controls.
    var others: [Speaker] { Selection.others(of: lead, in: speakers) }
    /// The first line of the menu bar icon's menu, from the saved speakers in use (Selection.menuHeader).
    var menuHeader: String { Selection.menuHeader(pairName: pairName, lead: lead, saved: settings.speakersInUse) }

    private var loop: Task<Void, Never>?
    private var tick = 0
    /// The most recent write task per control. A newer write to the same control cancels the one in
    /// flight, so a late result of the older write cannot repaint the badge.
    private var inflight: [String: Task<Void, Never>] = [:]
    /// Counts the changes of lead. The pending values and badges belong to the lead they were written to.
    private var leadCount = 0
    /// When a write began: a result from before a Reset or a change of lead is not shown.
    private struct Turn: Equatable { let generation: Int; let lead: Int }
    private var turn: Turn { Turn(generation: RequestRegistry.shared.generation, lead: leadCount) }
    /// Sends a tone setting again that failed on a speaker of the lead's group, per control.
    private var retries: [String: () -> Void] = [:]
    /// Values a speaker confirmed recently. A refresh pass that began before one of them carries an
    /// older reading, so the value is put on top of that pass's result.
    private var recentPatches: [(at: Date, bases: [String], change: (inout Speaker) -> Void)] = []
    /// The same for the active listening mode, which is not a field of a speaker.
    private var modeVerifiedAt: Date?
    /// Bases discovered through a primary's proxy; they are not saved to Settings because they only
    /// exist while the pair does.
    private var proxyBases: [String] = []
    /// True once the topology was read while a speaker answered; cleared when none does, so the pair
    /// is read on the very tick a speaker comes back rather than up to three ticks later. Cleared too when
    /// a new secondary turns up, or an association does not answer (silentAssociations).
    private var topologyFresh = false
    /// Set by refreshNow(), used up by the next pass that begins.
    private var topologyWanted = false
    /// The speakers that answered on the last topology read while their association did not. Each is read
    /// again on the next pass once in a row, so a product without the pairing API is not read on every pass.
    private var silentAssociations: Set<String> = []
    /// The primary whose pair name and link grade are shown: the lead, when it answered as a primary.
    private var pairBase: String?
    /// The lead after the last topology read. Another lead has its pair and listening modes read on the
    /// pass it takes over, so the title, the link badge and the mode chips are never another speaker's.
    private var topologyLead: String?
    /// Saved addresses asked for their serial number this launch (Selection.serialRequests).
    private var serialsAsked: Set<String> = []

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
                    seconds = await MainActor.run { self?.settings.healthIntervalSeconds ?? 5 }
                } else {
                    seconds = attempt < 6 ? 1.5 : await MainActor.run { self?.settings.healthIntervalSeconds ?? 5 }
                }
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil }

    /// A pass the user asked for, by opening a view or with Refresh now, reads the pair and the listening modes too:
    /// the full panel or another app may have changed them since the last fourth pass.
    func refreshNow() {
        topologyWanted = true
        Task { await refresh() }
    }

    // — saved speakers ————————————————————————————————————————————————

    /// Add in Settings › Speakers (Settings.add); false when the address is in use already. The speaker is
    /// asked for its serial number when it answers without one, even at an address asked earlier in this
    /// launch: it may have been forgotten during a pass, or set aside, and another speaker may answer there now.
    func add(_ base: String, serial: String = "") -> Bool {
        guard settings.add(base, serial: serial) else { return false }
        serialsAsked.remove(base)
        return true
    }

    // — polling ————————————————————————————————————————————————

    private var refreshing = false
    private var refreshAgain = false

    /// Coalesces overlapping callers (the polling loop, refreshNow(), and every successful write's
    /// post-write refresh all call this independently): without this guard, two probe rounds in flight
    /// at once race on `speakers`/`proxyBases`/`pairName`, and whichever happens to finish last wins —
    /// even when it started first and is answering with older data.
    ///
    /// Each pass runs in a task of its own: a caller that is cancelled while it waits (a write that a
    /// newer one or Reset replaced, the polling loop at quit) must not cancel the probes with it,
    /// or every speaker would be marked offline until the next poll. The tests run their passes here.
    func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        repeat {
            refreshAgain = false
            await Task { await self.performRefresh() }.value
        } while refreshAgain
        refreshing = false
    }

    private func performRefresh() async {
        let started = Date()
        let saved = settings.speakers
        // A forgotten primary or lead takes its pair and modes with it on this pass, even if nothing answers.
        if Selection.dropsTopology(pairBase: pairBase, topologyLead: topologyLead, saved: saved) {
            pairName = nil; pairBase = nil; topologyLead = nil; linkQuality = ""; linkDetail = ""
            dropModes()
            dropWrites()
        }
        updateSetAside(reads: [:], answered: [])     // an address whose primary, or itself, is no longer saved is released
        let inUse = settings.speakersInUse
        // A proxied secondary exists only through its primary: when the primary is removed or set aside, so is it.
        proxyBases.removeAll { !inUse.contains(SpeakerAPI.host(of: $0)) }
        let bases = inUse + proxyBases.filter { !saved.contains($0) }
        // A set-aside address is asked only once its primary stops answering (Selection.asksAside).
        let aside = Selection.asksAside(settings.setAside, previous: speakers)
        guard !bases.isEmpty else {
            speakers = []; pairName = nil; pairBase = nil; topologyLead = nil; linkQuality = ""; linkDetail = ""
            topologyFresh = false
            return
        }
        tick += 1
        let wanted = topologyWanted
        topologyWanted = false
        // Names are read again every fourth pass, so a speaker renamed elsewhere (by the pairing wizard,
        // for example) shows its new name.
        let rename = tick % 4 == 1

        // A secondary's address carries its serial number. It is asked for only through a primary that
        // has just answered, so a Mac on another network does not send it to whoever has that address there.
        let steps = Selection.probeOrder(bases + aside)
        var found = await probeAll(steps.first, rename: rename)
        // A speaker that answers at a set-aside address is on the Wi-Fi, so no secondary: the address is in use
        // again from this pass. One that does not answer is not shown.
        updateSetAside(reads: [:], answered: Set(found.filter { $0.online && aside.contains($0.base) }.map(\.base)))
        found.removeAll { settings.setAside[SpeakerAPI.host(of: $0.base)] != nil }
        let answered = Set(found.filter(\.online).map(\.base))
        let reachable = steps.behind.filter { answered.contains(SpeakerAPI.host(of: $0)) }
        found += await probeAll(reachable, rename: rename)
        for base in steps.behind where !reachable.contains(base) {
            found.append(Self.unasked(base: base, previous: speakers.first { $0.base == base }))
        }

        // Topology and the mode list change rarely, so they are read every fourth tick. They are also read on
        // the tick a saved speaker answers that did not answer on the last one, so a pair that comes up, at a
        // cold start or after a single speaker, leads at once rather than up to 20 s later, and on the tick
        // another speaker leads. Each probe kept its speaker's last role, so the lead is known here.
        let anyOnline = found.contains { $0.online }
        let lastLead = topologyLead
        let slow = Selection.readsTopology(tick: tick, anyOnline: anyOnline, fresh: topologyFresh && !wanted,
                                           cameUp: Selection.cameUp(found, previous: speakers, saved: saved),
                                           lead: Selection.lead(of: found)?.base, lastLead: lastLead)
        if slow {
            topologyFresh = anyOnline
            await readTopology(into: &found)     // clears the flag again for a new secondary or a silent association
            topologyLead = Selection.lead(of: found)?.base
        } else {
            carryTopology(into: &found)
        }
        if !anyOnline { topologyFresh = false }
        // The mode chips belong to the lead: another lead's are read below, and none are offered until then.
        if topologyLead != lastLead { dropModes() }
        // So do the values and badges of the writes under way: they are not the new lead's.
        if lastLead != nil, topologyLead != lastLead { dropWrites() }
        askSerials(found)
        // Log the transitions only: a line every five seconds would bury anything worth reading.
        for speaker in found {
            let previous = speakers.first { $0.base == speaker.base }
            if previous?.online != speaker.online, speaker.online || speaker.status == "OFFLINE" {
                log("\(speaker.name) [\(speaker.base)]: \(speaker.online ? "online" : "offline")",
                    speaker.online ? .good : .warn)
            } else if let previous, previous.status != speaker.status, speaker.online {
                log("\(speaker.name): \(previous.status) → \(speaker.status)", .info)
            }
        }
        // Whatever was confirmed before this pass began is in its readings; what came later is newer.
        recentPatches.removeAll { $0.at < started }
        for p in recentPatches {
            for i in found.indices where p.bases.contains(found[i].base) { p.change(&found[i]) }
        }
        speakers = order(found)
        if slow { await readModes(started: started) }
    }

    /// The mode chips, the active mode, its confirmation, a write's pending chip and its badge are the lead's:
    /// another lead shows none of them until its own modes are read.
    private func dropModes() {
        modes = []; activeModeID = nil; modeVerifiedAt = nil; pending.mode = nil; apply["mode"] = nil
    }

    /// Forgets what the controls show of the last lead's writes. The writes themselves go on: the user asked for them.
    private func dropWrites() {
        leadCount += 1
        pending = Pending()
        apply.removeAll()
        retries.removeAll()
    }

    /// Selection.setAside, kept in Settings, with one log line for each address set aside or released, never
    /// one per pass.
    private func updateSetAside(reads: [String: String], answered: Set<String>) {
        let current = settings.setAside
        let next = Selection.setAside(current, reads: reads, answered: answered, saved: settings.speakers, serials: settings.serials)
        guard next != current else { return }
        for (address, primary) in next.sorted(by: { $0.key < $1.key }) where current[address] == nil {
            log("\(address) is set aside: the speaker saved there is now the secondary of \(primary)", .info)
        }
        for address in current.keys.sorted() where next[address] == nil {
            log("\(address) is no longer set aside", .info)
        }
        settings.setAside = next
    }

    /// Asks a saved speaker that answered without a serial number recorded for it, once per launch and again
    /// after Add, so a later scan can move it to a new address. Add by address relies on this too.
    private func askSerials(_ found: [Speaker]) {
        let requests = Selection.serialRequests(answered: found.filter(\.online).map(\.base), saved: settings.speakers,
                                                serials: settings.serials, asked: serialsAsked)
        serialsAsked = requests.asked
        for base in requests.ask {
            Task {
                guard let serial = await link.serialNumber(base),
                      Selection.recordsSerial(serial, for: base, saved: settings.speakers,
                                              serials: settings.serials) else { return }
                settings.serials[base] = serial
            }
        }
    }

    /// Probes `bases` at the same time.
    private func probeAll(_ bases: [String], rename: Bool) async -> [Speaker] {
        guard !bases.isEmpty else { return [] }
        var found: [Speaker] = []
        let link = link
        await withTaskGroup(of: Speaker.self) { group in
            for base in bases {
                let previous = speakers.first { $0.base == base }
                group.addTask { await Self.probe(base: base, previous: previous, rename: rename, link: link) }
            }
            for await s in group { found.append(s) }
        }
        return found
    }

    /// A speaker without an answer this pass.
    nonisolated static func missed(_ speaker: Speaker) -> Speaker {
        var s = speaker
        s.online = false
        s.failures += 1
        // The first request after launch is refused while macOS evaluates the local network
        // permission, so one failure is not yet evidence that a speaker is gone.
        s.status = (s.lastOnline != nil || s.failures >= 2) ? "OFFLINE" : "CHECKING"
        return s
    }

    /// A secondary that was not asked this pass, because the primary it is reached through did not answer.
    private nonisolated static func unasked(base: String, previous: Speaker?) -> Speaker {
        var s = previous ?? Speaker(base: base)
        if s.name.isEmpty { s.name = base }
        s.lastCheck = Date()
        return missed(s)
    }

    /// One speaker's live state. Runs off the main actor: it is pure networking plus parsing.
    private nonisolated static func probe(base: String, previous: Speaker?, rename: Bool, link: Link) async -> Speaker {
        var s = previous ?? Speaker(base: base)
        if s.name.isEmpty { s.name = base }          // an unreachable speaker still shows its address
        s.lastCheck = Date()
        guard let raw = try? await link.json(base, "state", 3),
              let st = raw as? [String: Any] else {
            return missed(s)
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
        let title = Self.told(metadata["title"])
        let artist = Self.told(metadata["artistName"])
        s.track = title.isEmpty ? "" : (artist.isEmpty || artist == title ? title : "\(artist) — \(title)")
        s.status = statusWord(st)

        if rename || s.name.isEmpty || s.name == base {
            if let me = try? await link.json(base, "beolink/self", 3) as? [String: Any],
               let n = me["friendlyName"] as? String, !n.isEmpty {
                s.name = n
            } else if s.name.isEmpty {
                s.name = base
            }
        }
        return s
    }

    /// One word for what a speaker is doing. The same rules as `statusWord` in web/js/speaker.js, so
    /// the Control view and the full panel say the same thing about a speaker.
    private nonisolated static func statusWord(_ st: [String: Any]) -> String {
        let system = (st["systemState"] as? String) ?? ((st["systemState"] as? [String: Any])?["value"] as? String) ?? ""
        switch system {
        case "error": return "ERROR"
        case "firmwareUpdate": return "UPDATING"
        case "roomCompensation": return "CALIBRATING"
        case "selfDiagnostics": return "DIAGNOSING"
        case "shuttingDown": return "SHUTDOWN"
        case "initializing": return "BOOTING"       // "booted" means start-up has finished
        default: break
        }
        let power = ((st["powerState"] as? [String: Any])?["value"] as? String) ?? ""
        if power.lowercased().contains("standby") { return "STANDBY" }
        let play = ((st["playback"] as? [String: Any])?["state"] as? [String: Any])?["value"] as? String ?? ""
        switch play {
        case "started":
            let muted = ((st["volume"] as? [String: Any])?["muted"] as? [String: Any])?["muted"] as? Bool == true
            return muted ? "MUTED" : "PLAYING"
        case "paused": return "PAUSED"
        default: return "IDLE"
        }
    }

    // — stereo pair topology ————————————————————————————————————————

    private func readTopology(into list: inout [Speaker]) async {
        var names: [String: String] = [:]     // a primary's base → its pair's name
        var primaries: Set<String> = []       // the speakers that answered as a primary this pass
        var unread: Set<String> = []          // the speakers that keep what the last read found for them
        var reads: [String: String] = [:]     // the associations that answered → their secondary's serial, "" for none
        var discovered: [String] = []
        // Whether any association call actually completed this pass — every speaker being briefly
        // offline (a Wi-Fi hiccup, sleep/wake) must not be read as "the pair was dissolved": that would
        // clear pairName/linkQuality and log a false "no stereo pair" for a pair that is still configured
        // and about to reconnect.
        var answered = false
        var silent: Set<String> = []          // the speakers that answer whose association did not

        for i in list.indices where list[i].online && !list[i].base.contains("/proxy/") {
            let base = list[i].base
            guard let assoc = try? await link.json(base, "speakerlink/association", 4) as? [String: Any] else {
                unread.insert(base)
                silent.insert(base)
                continue
            }
            answered = true
            reads[base] = ""
            let type = assoc["type"] as? String ?? "standalone"
            guard type != "standalone" else { list[i].role = .standalone; list[i].side = .unknown; continue }

            // On the primary the association carries both channels; a secondary only reports {"type":"secondary"}.
            if let prim = assoc["primary"] as? [String: Any] {
                list[i].role = .primary
                list[i].side = side(of: prim["channel"] as? String)
                primaries.insert(base)
                names[base] = assoc["name"] as? String
                if let sec = assoc["secondary"] as? [String: Any], let serial = sec["serialNumber"] as? String {
                    reads[base] = serial
                    let proxy = "\(SpeakerAPI.host(of: base))/proxy/\(serial)"
                    discovered.append(proxy)
                    if let j = list.firstIndex(where: { $0.base == proxy }) {
                        list[j].role = .secondary
                        list[j].side = side(of: sec["channel"] as? String)
                    }
                }
            } else {
                list[i].role = .secondary
                list[i].side = .unknown
            }
        }
        // A speaker that missed only this one probe keeps its place as the lead (Selection.countsAsAnswering),
        // and with it what the last read found: its pair, its link grade and its secondary.
        for s in list where !s.online && Selection.countsAsAnswering(s) && !s.base.contains("/proxy/") {
            unread.insert(s.base)
        }
        // A pair that comes up with its association silent is a standalone speaker until it is read, so the
        // next pass reads it again; a speaker whose association was silent on the last read too is not.
        if !silent.isSubset(of: silentAssociations) { topologyFresh = false }
        silentAssociations = silent

        guard answered else { return }   // nobody answered this pass — leave the last known topology alone

        // A secondary reachable only through the primary appears as a new base on the next cycle; force
        // that next cycle to re-read topology immediately (instead of waiting for the every-4th-tick
        // schedule) so it does not sit mislabelled as standalone/unknown-side for up to three ticks.
        let newlyDiscovered = discovered.contains { base in !list.contains { $0.base == base } }
        for b in discovered where !proxyBases.contains(b) { proxyBases.append(b) }
        // A primary in unread keeps its secondary until its association says otherwise.
        proxyBases.removeAll { b in
            !discovered.contains(b) && !(list.first { $0.base == b }?.online ?? false) && !unread.contains(SpeakerAPI.host(of: b))
        }
        if newlyDiscovered { topologyFresh = false }
        // The address a secondary had on the Wi-Fi is not its own while it is paired. It stays saved, so the
        // speaker is back once the pair is undone, and leaves this pass's list before anything shows it. An
        // address that a scan freed while this pass ran is not set aside again before a pass has probed it.
        updateSetAside(reads: reads, answered: Selection.answered(list, inUse: settings.speakersInUse))
        list.removeAll { settings.setAside[SpeakerAPI.host(of: $0.base)] != nil }

        // The title and the link badge are the lead's pair's. A lead that keeps what the last read found for
        // it (see unread), while another speaker's association answered, keeps them too.
        let lead = Selection.lead(of: list)
        if let lead, lead.base == pairBase, unread.contains(lead.base) { return }
        let pairLead = lead.flatMap { $0.role == .primary && primaries.contains($0.base) ? $0 : nil }
        let name = pairLead.flatMap { names[$0.base] }
        var (quality, detail) = ("", "")
        if let pairLead {
            if let health = await linkHealth(primary: pairLead.base) {
                (quality, detail) = health
            } else if pairLead.base == pairBase {
                (quality, detail) = (linkQuality, linkDetail)     // no answer says nothing about the link
            }
        }
        if name != pairName {
            log(name.map { "stereo pair “\($0)” detected" } ?? "no stereo pair", name == nil ? .warn : .good)
        }
        pairName = name
        pairBase = pairLead?.base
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

    /// One short sentence about the link, from the primary's own view of its secondary. nil without an answer.
    private func linkHealth(primary base: String) async -> (String, String)? {
        guard let answer = try? await link.json(base, "speakerlink/status", 4) else { return nil }
        guard let st = answer as? [String: Any], let peers = st["speakers"] as? [[String: Any]], let peer = peers.first else {
            return ("DOWN", "the primary did not report a secondary")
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

    private func readModes(started: Date) async {
        guard let p = lead else { modes = []; activeModeID = nil; return }
        // A lead that missed only this one probe keeps its modes; one that does not answer offers none.
        guard p.online else {
            if !Selection.countsAsAnswering(p) { modes = []; activeModeID = nil }
            return
        }
        if let list = try? await link.json(p.base, "sound/listening-modes", 5) as? [[String: Any]] {
            modes = list.compactMap { m in
                guard let id = m["id"] as? Int, let n = m["name"] as? String else { return nil }
                return (id: id, name: n)
            }
        }
        let active = try? await link.json(p.base, "sound/listening-modes/active", 4) as? [String: Any]
        // A mode confirmed after this pass began is newer than what the pass read.
        if let modeVerifiedAt, modeVerifiedAt >= started { return }
        if let active {
            activeModeID = active["id"] as? Int
        } else {
            // A failed read must not leave a mode selected that may no longer be active, for example after a
            // change made on the speaker itself or in the full panel while this read timed out.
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
            try await link.send(base, method, path, data, settings.requestTimeoutSeconds)
        } catch {
            // A write that a newer one or Reset cancelled mid-request did not fail.
            if Task.isCancelled || generation != RequestRegistry.shared.generation { return "cancelled" }
            let message = (error as? APIError)?.message ?? error.localizedDescription
            log("\(base) \(method) \(path): \(message)", .error)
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
        let message = lastReadError.map { "could not verify: \($0)" } ?? "the speaker did not report the new value"
        log("\(base) \(method) \(path): \(message)", .warn)
        return message
    }

    /// One write to one speaker. `verified` runs once the speaker has reported the value back;
    /// `settled` runs when the write has a result either way, and is where a setter drops its
    /// pending value. Neither runs for a write that a newer one, Reset or a change of lead
    /// replaced: the newer write has set its own pending value, and the other two clear them all. A result that `shown` refuses when it
    /// comes back is not shown, but the write is over: `settled` runs, and a badge that still says it is
    /// under way goes. The lead can move while no speaker answers, and then no topology read clears them.
    private func write<T: Equatable>(key: String, base: String, method: String, path: String,
                                     body: [String: Any]?, expected: T,
                                     shown: (@MainActor () -> Bool)? = nil,
                                     verified: (@MainActor () -> Void)? = nil,
                                     settled: (@MainActor () -> Void)? = nil,
                                     readBack: @escaping (String) async throws -> T?) {
        inflight[key]?.cancel()          // the newest value of this control is the one that counts
        let turn = turn
        apply[key] = .sending
        let task = Task { [weak self] in
            guard let self else { return }
            let failure = await self.performWrite(base: base, method: method, path: path,
                                                  body: body, expected: expected, readBack: readBack)
            guard !Task.isCancelled, turn == self.turn else { return }
            guard shown?() ?? true else {
                settled?()
                if self.apply[key]?.inProgress == true { self.apply[key] = nil }
                return
            }
            if failure == nil { verified?() }
            settled?()
            self.apply[key] = failure.map { ApplyState.failed($0) } ?? .applied(Date())
            if failure == nil { await self.refresh() }
        }
        keep(task, for: key)
    }

    /// Volume and mute share a badge in the views. A failure the user has already seen and acted
    /// past is dropped when they use the other control, so it does not sit there for ever.
    private func forgetFailure(_ key: String) {
        if case .failed = apply[key] { apply[key] = nil }
    }

    /// Makes `task` the write in flight for its control and registers it, so Reset can cancel it.
    /// The task itself is registered, not a wrapper: cancelling must reach the request.
    private func keep(_ task: Task<Void, Never>, for key: String) {
        inflight[key] = task
        let id = RequestRegistry.shared.track(task)
        Task { _ = await task.value; RequestRegistry.shared.done(id) }
    }

    private nonisolated func readState(_ base: String, _ pick: @escaping ([String: Any]) -> Any?) async throws -> Any? {
        guard let st = try await link.json(base, "state", 6) as? [String: Any] else { return nil }
        return pick(st)
    }

    /// Puts a value the speakers have just reported back into the model, so a control shows it at
    /// once instead of the old value until the next poll.
    private func patch(_ bases: [String], _ change: @escaping (inout Speaker) -> Void) {
        for i in speakers.indices where bases.contains(speakers[i].base) { change(&speakers[i]) }
        recentPatches.append((at: Date(), bases: bases, change: change))
    }

    private func adjustment(_ name: String) -> (String) async throws -> Int? {
        { base in
            let v = try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?[name]
            }
            return v as? Int
        }
    }

    // — the controls ————————————————————————————————————————————————

    /// The lead, while it answers. A control without it fails at once instead of waiting for the timeout.
    private var reachableLead: Speaker? { lead.flatMap { $0.online ? $0 : nil } }

    func setVolume(_ v: Int) {
        guard let p = reachableLead else { apply["volume"] = .failed("no speaker is reachable"); return }
        forgetFailure("mute")
        pending.volume = v
        write(key: "volume", base: p.base, method: "PUT", path: "sound/volume/level",
              body: ["level": v], expected: v,
              verified: { [weak self] in self?.patch([p.base]) { $0.volume = v } },
              settled: { [weak self] in self?.pending.volume = nil }) { base in
            try await self.readState(base) { st in
                ((st["volume"] as? [String: Any])?["level"] as? [String: Any])?["level"]
            } as? Int
        }
    }

    /// Its result is shown on the volume row's badge, next to the button (ControlView.volumeBadge).
    func toggleMute() {
        guard let p = reachableLead else { apply["mute"] = .failed("no speaker is reachable"); return }
        let want = !(pending.muted ?? p.muted)      // a second press during the write undoes the first
        forgetFailure("volume")
        pending.muted = want
        write(key: "mute", base: p.base, method: "PUT", path: "sound/volume/mute",
              body: ["muted": want], expected: want,
              verified: { [weak self] in self?.patch([p.base]) { $0.muted = want } },
              settled: { [weak self] in self?.pending.muted = nil }) { base in
            try await self.readState(base) { st in
                ((st["volume"] as? [String: Any])?["muted"] as? [String: Any])?["muted"]
            } as? Bool
        }
    }

    func setBass(_ v: Int) {
        onBoth(key: "bass", path: "sound/settings/adjustments/bass", value: v,
               hold: { $0.bass = $1 }, patch: { $0.bass = v }, read: adjustment("bass"))
    }
    func setTreble(_ v: Int) {
        onBoth(key: "treble", path: "sound/settings/adjustments/treble", value: v,
               hold: { $0.treble = $1 }, patch: { $0.treble = v }, read: adjustment("treble"))
    }

    func setDirectivity(_ v: String) {
        onBoth(key: "directivity", path: "sound/settings/adjustments/directivity", value: v,
               hold: { $0.directivity = $1 }, patch: { $0.directivity = v }) { base in
            try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?["directivity"]
            } as? String
        }
    }

    func setLoudness(_ on: Bool) {
        onBoth(key: "loudness", path: "sound/settings/adjustments/loudness", value: on,
               hold: { $0.loudness = $1 }, patch: { $0.loudness = on }) { base in
            try await self.readState(base) { st in
                ((st["soundSettings"] as? [String: Any])?["adjustments"] as? [String: Any])?["loudness"]
            } as? Bool
        }
    }

    /// Beosonic is not mirrored across a pair by the speakers themselves (verified against the hardware),
    /// so the app writes it to both speakers of the pair and verifies each one.
    func setTone(x: Double, y: Double) {
        let rx = (x * 100).rounded() / 100, ry = (y * 100).rounded() / 100
        guard let reach = Selection.reach(lead: lead, group: group) else {
            retries["tone"] = nil
            apply["tone"] = .failed("no speaker is reachable")
            return
        }
        let targets = reach.targets
        let turn = turn
        apply["tone"] = .sending
        pending.toneX = rx
        pending.toneY = ry
        // A newer position supersedes this one: dragging the pad must not end in a stale "mismatch".
        inflight["tone"]?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = [], confirmed: [String] = []
            for speaker in targets {
                guard !Task.isCancelled else { return }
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
                if let failure { failures.append("\(speaker.name): \(failure)") } else { confirmed.append(speaker.base) }
            }
            guard !Task.isCancelled, turn == self.turn else { return }
            self.patch(confirmed) { $0.toneX = rx; $0.toneY = ry }
            self.pending.toneX = nil
            self.pending.toneY = nil
            self.retries["tone"] = { [weak self] in self?.setTone(x: rx, y: ry) }
            self.apply["tone"] = Selection.outcome(failures: failures, secondaryMissing: reach.secondaryMissing)
                .map { ApplyState.failed($0) } ?? .applied(Date())
            await self.refresh()
        }
        keep(task, for: "tone")
    }

    /// One write applied to the lead's group, the speakers of the pair that answer, reported under a
    /// single badge. A failure anywhere is a failure: the badge never says "applied" while one speaker
    /// refused or did not answer. The speakers that took the value show it, and Retry sends it again.
    /// `hold` sets or clears the control's pending value; `patch` writes the confirmed one into a speaker.
    private func onBoth<T: Equatable>(key: String, path: String, value: T,
                                      hold: @escaping (inout Pending, T?) -> Void,
                                      patch change: @escaping (inout Speaker) -> Void,
                                      read: @escaping (String) async throws -> T?) {
        guard let reach = Selection.reach(lead: lead, group: group) else {
            retries[key] = nil
            apply[key] = .failed("no speaker is reachable")
            return
        }
        let targets = reach.targets
        let turn = turn
        apply[key] = .sending
        hold(&pending, value)
        inflight[key]?.cancel()          // the newest value of this control is the one that counts
        let task = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = [], confirmed: [String] = []
            for speaker in targets {
                guard !Task.isCancelled else { return }
                let failure = await self.performWrite(base: speaker.base, method: "PUT", path: path,
                                                      body: ["value": value], expected: value, readBack: read)
                if let failure { failures.append("\(speaker.name): \(failure)") } else { confirmed.append(speaker.base) }
            }
            guard !Task.isCancelled, turn == self.turn else { return }
            self.patch(confirmed, change)
            hold(&self.pending, nil)
            self.retries[key] = { [weak self] in self?.onBoth(key: key, path: path, value: value, hold: hold, patch: change, read: read) }
            self.apply[key] = Selection.outcome(failures: failures, secondaryMissing: reach.secondaryMissing)
                .map { ApplyState.failed($0) } ?? .applied(Date())
            await self.refresh()
        }
        keep(task, for: key)
    }

    /// Whether a tone setting failed on a speaker of the pair and can be sent again. The control shows the primary's
    /// value, so choosing the same value there changes nothing.
    func canRetry(_ key: String) -> Bool {
        guard case .failed = apply[key] else { return false }
        return retries[key] != nil
    }
    func retry(_ key: String) { retries[key]?() }

    func activateMode(_ id: Int) {
        guard let p = reachableLead else { apply["mode"] = .failed("no speaker is reachable"); return }
        // The mode list is re-read only every few polls; the verified id is the active one now.
        pending.mode = id
        write(key: "mode", base: p.base, method: "POST", path: "sound/listening-modes/\(id)/activate",
              body: nil, expected: id,
              // The chips and their badge are the lead's: a result from a speaker that no longer leads is not shown.
              shown: { [weak self] in Selection.confirmsMode(from: p.base, lead: self?.lead) },
              verified: { [weak self] in
                  self?.activeModeID = id
                  self?.modeVerifiedAt = Date()
              },
              settled: { [weak self] in self?.pending.mode = nil }) { base in
            guard let a = try await self.link.json(base, "sound/listening-modes/active", 6) as? [String: Any] else { return nil }
            return a["id"] as? Int
        }
    }

    /// Route and verification are the full panel's (the `[data-cmd]` handler in web/js/speaker.js):
    /// playback/command/<cmd>. Play and pause end in a playback state to read back; skip and
    /// prev do not change it, so they are reported as sent, not as applied.
    func transport(_ command: String) {
        guard let p = reachableLead else { apply["transport"] = .failed("no speaker is reachable"); return }
        let expect: String?
        switch command {
        case "play": expect = "started"
        case "pause": expect = "paused"
        default: expect = nil
        }
        guard let expect else {
            sendUnverified(key: "transport", base: p.base, method: "POST", path: "playback/command/\(command)")
            return
        }
        write(key: "transport", base: p.base, method: "POST", path: "playback/command/\(command)",
              body: nil, expected: expect) { base in
            try await self.readState(base) { st in
                ((st["playback"] as? [String: Any])?["state"] as? [String: Any])?["value"]
            } as? String
        }
    }

    /// A request with nothing to read back: the badge says "sent" once the speaker accepts it.
    private func sendUnverified(key: String, base: String, method: String, path: String) {
        inflight[key]?.cancel()
        let turn = turn
        apply[key] = .sending
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.link.send(base, method, path, nil, self.settings.requestTimeoutSeconds)
            } catch {
                guard !Task.isCancelled, turn == self.turn else { return }
                self.apply[key] = .failed((error as? APIError)?.message ?? error.localizedDescription)
                return
            }
            guard !Task.isCancelled, turn == self.turn else { return }
            self.apply[key] = .sent(Date())
            await self.refresh()
        }
        keep(task, for: key)
    }

    func standby() {
        guard let p = reachableLead else { apply["standby"] = .failed("no speaker is reachable"); return }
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
    /// side; the proof it worked is the speaker fetching the file from the test-sound listener.
    func playTest(_ which: TestSound) {
        guard let media = mediaBase else {
            apply["test"] = .failed("no test sounds: check Settings › Sound tests")
            return
        }
        let targets: [String]
        switch Selection.testPlan(which, lead: lead, group: group, paired: pairName != nil) {
        case .play(let bases): targets = bases
        case .refuse(let why): apply["test"] = .failed(why); return
        }
        let file: String
        switch which {
        case .left:  file = "word-left-mono.wav"
        case .right: file = "word-right-mono.wav"
        case .both:  file = "speaker-a.wav"
        }
        inflight["test"]?.cancel()       // a newer test replaces one still waiting for its clip to be fetched
        apply["test"] = .sending
        let since = Date().timeIntervalSince1970 * 1000 - 1000
        let volume = settings.testVolume
        // Tracked like every other write, so Reset cancels it and it cannot repaint the badge afterwards.
        let turn = turn
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                for base in targets {
                    let body = try JSONSerialization.data(withJSONObject: [
                        "uri": ["location": "\(media)/\(file)"], "volumeAbsolute": volume,
                    ])
                    try await self.link.send(base, "POST", "overlay/play", body, 30)
                }
            } catch {
                guard !Task.isCancelled, turn == self.turn else { return }
                self.apply["test"] = .failed((error as? APIError)?.message ?? error.localizedDescription)
                return
            }
            guard !Task.isCancelled, turn == self.turn else { return }
            self.apply["test"] = .verifying
            for delay in [1.2, 3.0, 6.0, 10.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, turn == self.turn else { return }
                // One download per speaker. Downloads are counted, not source addresses: a paired
                // secondary can reach this Mac through its primary, and then both come from one address.
                if MediaLog.shared.downloads(of: file, since: since) >= targets.count {
                    self.apply["test"] = .fetched(Date())
                    return
                }
            }
            self.apply["test"] = .failed("the speaker did not fetch the clip")
        }
        keep(task, for: "test")
    }

    /// Cancels every request in flight and clears the badges, as Reset does in the full panel.
    func reset() {
        let n = RequestRegistry.shared.cancelAll()
        dropWrites()
        log("reset: cancelled \(n) request(s)", .warn)
        refreshNow()
    }
}
