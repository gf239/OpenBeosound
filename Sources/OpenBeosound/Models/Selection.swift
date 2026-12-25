import Foundation

// Which speakers the popover and the Control window act on, and when a network scan saves speakers.
// PairModel, ScanModel, the views and AppDelegate follow this one design:
//
// - The lead is the one saved speaker the controls act on. A secondary reached through another listed
//   speaker belongs to that speaker and never leads. Among the rest, one that answers comes first, then a
//   pair's primary before a single speaker, then the lowest address. Probe order and sides play no part.
//   A speaker that answered before still counts as answering after one missed probe: one late answer does
//   not move the lead, and the lead keeps its pair, its secondary and its listening modes. On the second
//   miss in a row, another speaker that answers takes the lead.
// - The lead's group is the lead and the speakers reached through its proxy: its secondary.
// - Volume, mute, listening mode, playback and Standby go to the lead. Bass, treble, Beosonic, directivity,
//   loudness and Say “A” go to the lead's group, Say “Left” and “Right” to that side's speaker in it.
//   No control reaches another saved speaker.
// - While the lead does not answer, its controls are disabled. After one missed probe they are not yet, and
//   every control fails at once: Say “Left” and “Right” with "that speaker
//   is not reachable", the others with "no speaker is reachable". While its secondary does not answer, the
//   tone controls write the primary and say "primary only: the secondary is not reachable", and Say “A” is
//   refused: "the secondary speaker is not reachable".
// - The tiles show the lead's group; the other speakers are listed under them with their state. The title,
//   the link badge, the listening modes, the right-click header and the menu bar volume follow the lead:
//   another lead has its pair and its modes read on the pass it takes over.
// - The address a pair's secondary had on the Wi-Fi stays saved, with its serial number. While the primary
//   lists that secondary, the address is set aside, across launches too: it is not shown or listed, and it
//   is asked only while that primary does not answer. It is used again once the pair is undone, the primary
//   is forgotten, a speaker answers at that address or the user adds it. A sweep that finds another speaker
//   there drops it.
// - A sweep saves a speaker on its own only when it began with no speaker saved and none ever forgotten,
//   and exactly one speaker answered: one speaker, or the primary of one stereo pair. Otherwise it lists
//   what it found, each with Add. Every sweep moves a saved speaker that it finds at a new address, by the
//   serial number recorded for it, with the addresses it set aside; a saved speaker that answers without
//   one is asked for it.
// - The app sweeps at launch on the same condition, and once more the first time the popover or the
//   Control window opens after that sweep has ended without finding a speaker. Forget is final: only Add
//   brings a speaker back.

/// The speakers the controls act on. Pure functions of the list PairModel publishes, in display order.
enum Selection {
    typealias Speaker = PairModel.Speaker

    /// The badge a tone control shows when the primary took the value and its secondary did not answer.
    static let primaryOnly = "primary only: the secondary is not reachable"

    /// True when `speaker` is reached through `host`'s proxy, as a pair's secondary is through its primary.
    static func isBehind(_ speaker: Speaker, _ host: Speaker) -> Bool {
        speaker.base.hasPrefix(host.base + "/proxy/")
    }

    /// The speaker the controls act on; nil while no speaker is saved or the first pass has not reported them.
    static func lead(of speakers: [Speaker]) -> Speaker? {
        let candidates = speakers.filter { s in !speakers.contains { isBehind(s, $0) } }
        return candidates.min { a, b in
            rank(a) != rank(b) ? rank(a) < rank(b) : addressOrder(a.base, b.base)
        }
    }

    private static func rank(_ s: Speaker) -> Int {
        let role: Int
        switch s.role {
        case .primary: role = 0
        case .standalone: role = 1
        case .secondary: role = 2
        }
        return (countsAsAnswering(s) ? 0 : 3) + role
    }

    /// Whether a speaker ranks as one that answers: it answered on this pass, or it answered before and has
    /// missed only this one probe. One late answer must not hand every control to another saved speaker.
    static func countsAsAnswering(_ s: Speaker) -> Bool {
        s.online || (s.lastOnline != nil && s.failures < 2)
    }

    /// By address as a number, so 192.168.1.9 comes before 192.168.1.10; the rest of a base breaks a tie.
    static func addressOrder(_ a: String, _ b: String) -> Bool {
        func number(_ base: String) -> UInt64 {
            let octets = SpeakerAPI.host(of: base).split(separator: ".").compactMap { UInt64($0) }
            guard octets.count == 4, octets.allSatisfy({ $0 <= 255 }) else { return .max }
            return octets.reduce(0) { $0 << 8 | $1 }
        }
        let (x, y) = (number(a), number(b))
        return x != y ? x < y : a < b
    }

    /// The lead and its proxied secondary, in display order: the tiles, and what the tone controls reach.
    static func group(of lead: Speaker?, in speakers: [Speaker]) -> [Speaker] {
        guard let lead else { return [] }
        return speakers.filter { $0.base == lead.base || isBehind($0, lead) }
    }

    /// Every saved speaker outside the lead's group: listed under the tiles, never written from there.
    static func others(of lead: Speaker?, in speakers: [Speaker]) -> [Speaker] {
        let mine = Set(group(of: lead, in: speakers).map(\.base))
        return speakers.filter { !mine.contains($0.base) }
    }

    /// What one tone write reaches: the members of the lead's group that answer, and whether one that
    /// does not answer is left out. nil while the lead does not answer.
    struct Reach {
        let targets: [Speaker]
        let secondaryMissing: Bool
    }

    static func reach(lead: Speaker?, group: [Speaker]) -> Reach? {
        guard let lead, lead.online else { return nil }
        return Reach(targets: group.filter(\.online), secondaryMissing: group.contains { !$0.online })
    }

    /// The badge after a tone write, from the failures of the speakers it reached: nil means applied.
    static func outcome(failures: [String], secondaryMissing: Bool) -> String? {
        guard secondaryMissing else { return failures.isEmpty ? nil : failures.joined(separator: " · ") }
        return failures.isEmpty ? primaryOnly : (failures + ["the secondary is not reachable"]).joined(separator: " · ")
    }

    enum TestPlan: Equatable {
        case play([String])          // the bases that get the clip
        case refuse(String)          // the badge
    }

    /// Where a speaker test goes. `paired` is true while the lead's pair has a name, as the popover then
    /// offers Left and Right.
    static func testPlan(_ which: PairModel.TestSound, lead: Speaker?, group: [Speaker], paired: Bool) -> TestPlan {
        switch which {
        case .left, .right:
            // No fallback to the primary: "Left" played on whichever speaker happens to lead, while the
            // sides are not known yet, would be wrong half the time.
            let side: PairModel.Side = which == .left ? .left : .right
            guard let speaker = group.first(where: { $0.side == side }) else {
                let word = which == .left ? "left" : "right"
                return .refuse(paired ? "the \(word) speaker of the pair is not known yet" : "Left and Right need a stereo pair")
            }
            return speaker.online ? .play([speaker.base]) : .refuse("that speaker is not reachable")
        case .both:
            guard let lead, lead.online else { return .refuse("no speaker is reachable") }
            if group.contains(where: { !$0.online }) { return .refuse("the secondary speaker is not reachable") }
            return .play(group.map(\.base))
        }
    }

    struct Badge: Equatable {
        let text: String
        let help: String
    }

    /// The link badge beside the title: the grade of the lead's pair, DOWN while the lead does not answer.
    static func linkBadge(pairName: String?, quality: String, detail: String, leadOnline: Bool) -> Badge? {
        guard pairName != nil, !quality.isEmpty else { return nil }
        if !leadOnline { return Badge(text: "DOWN", help: "no speaker of the pair answers") }
        return Badge(text: quality, help: detail.isEmpty ? "Quality of the wireless link between the two speakers" : detail)
    }

    /// The first line of the menu bar icon's menu. Without a lead it says "No speakers", or, with saved
    /// speakers in use, what the popover says: the first pass has not reported them yet.
    static func menuHeader(pairName: String?, lead: Speaker?, saved: [String]) -> String {
        guard let lead else { return saved.isEmpty ? "No speakers" : ScanPolicy.emptyTitle(saved: saved) }
        let name = pairName.flatMap { $0.isEmpty ? nil : $0 } ?? (lead.name.isEmpty ? lead.base : lead.name)
        return lead.online ? name : name + " (offline)"
    }

    /// Whether a polling pass reads the stereo pairs and the listening modes: every fourth pass, on a pass where
    /// a saved speaker answers that did not answer on the last one (`cameUp`), and while a speaker answers also
    /// when the last read is out of date (`fresh` is false: at a cold start, after no speaker answered, after a
    /// new secondary turned up or once after the association of a speaker that answers did not) or another
    /// speaker leads.
    static func readsTopology(tick: Int, anyOnline: Bool, fresh: Bool, cameUp: Bool, lead: String?, lastLead: String?) -> Bool {
        tick % 4 == 1 || cameUp || (anyOnline && (!fresh || lead != lastLead))
    }

    /// Whether a saved speaker answers on this pass that did not answer on the last one. A pair that comes up
    /// while a single speaker leads is a standalone speaker until its association is read, so it is read then.
    static func cameUp(_ found: [Speaker], previous: [Speaker], saved: [String]) -> Bool {
        found.contains { s in
            s.online && saved.contains(s.base) && !previous.contains { $0.base == s.base && $0.online }
        }
    }

    /// Whether the pair and the listening modes shown go at once, without waiting for a topology read: the
    /// pair's primary or the lead of the last read is no longer saved.
    static func dropsTopology(pairBase: String?, topologyLead: String?, saved: [String]) -> Bool {
        [pairBase, topologyLead].contains { base in base.map { !saved.contains($0) } ?? false }
    }

    /// Whether a listening mode that `base` reported back after a write is shown as the active one: only while
    /// that speaker still leads, as the mode chips are the lead's.
    static func confirmsMode(from base: String, lead: Speaker?) -> Bool {
        lead?.base == base
    }

    /// One polling pass in two steps. A base reached through a speaker that is polled too goes second, and
    /// is asked only if that speaker has just answered: the address of a secondary carries its serial number.
    static func probeOrder(_ bases: [String]) -> (first: [String], behind: [String]) {
        let behind = bases.filter { $0.contains("/proxy/") && bases.contains(SpeakerAPI.host(of: $0)) }
        return (bases.filter { !behind.contains($0) }, behind)
    }

    /// Saved addresses that a pair's secondary had on the Wi-Fi before it paired: the serial number recorded
    /// for them is the secondary's. Never the primary's own address, never a proxied one.
    static func staleAddresses(secondarySerial: String, primary host: String, saved: [String], serials: [String: String]) -> [String] {
        guard !secondarySerial.isEmpty else { return [] }
        return saved.filter { $0 != host && !$0.contains("/") && serials[$0] == secondarySerial }
    }

    /// The saved addresses set aside, each with the primary that set it aside (see staleAddresses). `reads`
    /// holds every association that answered on this topology read, by speaker, with the serial number of
    /// the secondary it lists ("" for none); a pass without a read passes none. `answered` holds the plain
    /// addresses that answered on this pass (on a read, see answered(_:inUse:)). An address is set aside once
    /// an association that answered lists the serial number recorded for it, whether or not that secondary
    /// answers through its primary. It stays set aside while that primary's association is not read, and is
    /// released once it answers without that serial number, or once the primary or the address is no longer
    /// saved. A secondary is not on the Wi-Fi: an address where a speaker answers is released, and not set
    /// aside while it answers.
    static func setAside(_ current: [String: String], reads: [String: String], answered: Set<String>,
                         saved: [String], serials: [String: String]) -> [String: String] {
        var next = current.filter { address, primary in
            saved.contains(address) && saved.contains(primary) && !answered.contains(address)
                && (reads[primary].map { $0 == serials[address] } ?? true)
        }
        // A read that ends after its primary was forgotten, or moved by a scan, sets nothing aside for it.
        for (primary, serial) in reads where saved.contains(primary) {
            for address in staleAddresses(secondarySerial: serial, primary: primary, saved: saved, serials: serials)
            where !answered.contains(address) {
                next[address] = primary
            }
        }
        return next
    }

    /// What a topology read passes to setAside as `answered`: the plain addresses that answered on this pass,
    /// and those in use that it did not probe. A scan or Add put those in use while the pass ran, for example a
    /// scan that found the secondary back on the Wi-Fi, so the read must not set them aside again. The next
    /// pass probes them.
    static func answered(_ list: [Speaker], inUse: [String]) -> Set<String> {
        let probed = Set(list.map(\.base))
        return Set(list.filter { $0.online && !$0.base.contains("/") }.map(\.base)
                   + inUse.filter { !$0.contains("/") && !probed.contains($0) })
    }

    /// The set-aside addresses a pass asks: those whose primary no longer counts as answering, or is set
    /// aside itself. While the primary answers, its association says whether the pair still stands. Once it
    /// stops, the pair may have been set up again the other way round, and a speaker that answers at the
    /// address is back on the Wi-Fi. At launch none is asked before its primary has been.
    static func asksAside(_ setAside: [String: String], previous: [Speaker]) -> [String] {
        setAside.filter { _, primary in
            setAside[primary] != nil || previous.contains { $0.base == primary && !countsAsAnswering($0) }
        }.keys.sorted()
    }

    /// The saved addresses in use: all but those set aside, and a secondary saved by its proxy path behind
    /// one. The popover shows these, Settings › Speakers lists them and the full panel starts from them.
    static func inUse(_ saved: [String], setAside: [String: String]) -> [String] {
        saved.filter { setAside[SpeakerAPI.host(of: $0)] == nil }
    }

    /// A scan recognises a saved speaker at a new address by its serial number. These are the saved plain
    /// addresses that answered with none recorded, to be asked for it, and the addresses asked so far: each
    /// once per launch, or again after Add saved it again (PairModel.add).
    static func serialRequests(answered: [String], saved: [String], serials: [String: String],
                               asked: Set<String>) -> (ask: [String], asked: Set<String>) {
        let ask = answered.filter { !$0.contains("/") && saved.contains($0) && (serials[$0] ?? "").isEmpty && !asked.contains($0) }
        return (ask, asked.filter { saved.contains($0) }.union(ask))
    }

    /// Whether the serial number a saved speaker gave is recorded: only while its address is still saved and
    /// still has none, as a scan or Add may have recorded one meanwhile.
    static func recordsSerial(_ serial: String, for base: String, saved: [String], serials: [String: String]) -> Bool {
        !serial.isEmpty && saved.contains(base) && (serials[base] ?? "").isEmpty
    }
}

/// When the app sweeps on its own and what a sweep saves (see the top of this file).
enum ScanPolicy {
    /// No speaker saved and none ever forgotten: the app may sweep at launch, and a sweep may save a
    /// speaker on its own.
    static func firstRun(saved: [String], forgot: Bool) -> Bool { saved.isEmpty && !forgot }

    /// The speaker a first-run sweep saves: the only one whose API answered. nil when none or several did,
    /// since which of several are the user's is theirs to say.
    static func onlySpeaker(_ found: [Found]) -> Found? {
        let speakers = found.filter { $0.api == "ok" }
        return speakers.count == 1 ? speakers[0] : nil
    }

    /// A speaker whose API answers at a set-aside address, as a sweep finds it: the saved entries after it. A
    /// speaker that answers is on the Wi-Fi, so the address is no secondary's. With the serial number recorded
    /// there it is that secondary, back on the Wi-Fi, and the address is used again. With another one, or
    /// none, the entry is stale: the address goes from the saved speakers, the serial numbers and the
    /// set-aside map, so a move or Add can use it as any other address. nil when `f` is not such a speaker.
    struct Freed: Equatable {
        let stale: Bool
        let speakers: [String]
        let serials: [String: String]
        let setAside: [String: String]
    }

    static func frees(_ f: Found, saved: [String], serials: [String: String], setAside: [String: String]) -> Freed? {
        guard f.api == "ok", setAside[f.ip] != nil else { return nil }
        let stale = f.serial != serials[f.ip]
        let speakers = stale ? saved.filter { $0 != f.ip } : saved
        var kept = serials
        if stale { kept.removeValue(forKey: f.ip) }
        return Freed(stale: stale, speakers: speakers, serials: kept,
                     setAside: Selection.setAside(setAside, reads: [:], answered: [f.ip], saved: speakers, serials: kept))
    }

    /// A saved speaker found at a new address, for example after a DHCP lease change: the saved entries
    /// with the old address replaced, its proxied secondary's too. The addresses it set aside stay aside for
    /// it there, and its old address is no longer set aside if it was: a secondary is not on the Wi-Fi. nil
    /// when `found` is not one.
    struct Move: Equatable {
        let from: String
        let speakers: [String]
        let serials: [String: String]
        let setAside: [String: String]
    }

    static func move(_ f: Found, saved: [String], serials: [String: String], setAside: [String: String]) -> Move? {
        guard f.api == "ok", !f.serial.isEmpty, !saved.contains(f.ip),
              let stale = serials.filter({ $0.value == f.serial && $0.key != f.ip && saved.contains($0.key) }).keys.min()
        else { return nil }
        let behind = stale + "/proxy/"
        var seen = Set<String>()
        let speakers = saved
            .map { $0 == stale ? f.ip : $0.hasPrefix(behind) ? f.ip + String($0.dropFirst(stale.count)) : $0 }
            .filter { seen.insert($0).inserted }
        var moved = serials
        moved.removeValue(forKey: stale)
        moved[f.ip] = f.serial
        return Move(from: stale, speakers: speakers, serials: moved,
                    setAside: Selection.setAside(setAside.mapValues { $0 == stale ? f.ip : $0 }, reads: [:],
                                                 answered: [f.ip], saved: speakers, serials: moved))
    }

    /// Whether to sweep once more after the launch sweep: on macOS 15 or later that sweep can be refused
    /// while macOS still asks for local network access. True when it is over and found no speaker, and
    /// nothing has been saved or forgotten since. `armed` is the app's own once-only switch.
    static func retriesLaunchSweep(armed: Bool, saved: [String], forgot: Bool, phase: ScanModel.Phase, found: [Found]) -> Bool {
        guard armed, firstRun(saved: saved, forgot: forgot) else { return false }
        switch phase {
        case .finished, .failed: return !found.contains { $0.api == "ok" }
        default: return false
        }
    }

    /// The first line the popover shows while it has no speaker to show. With speakers saved, the first pass
    /// has not reported them yet: it is still asking them.
    static func emptyTitle(saved: [String]) -> String {
        switch saved.count {
        case 0: return "No speakers yet."
        case 1: return "Asking the saved speaker…"
        default: return "Asking the saved speakers…"
        }
    }

    /// What the popover says under that line, from the last sweep; nothing while it asks the saved speakers.
    static func emptyNote(phase: ScanModel.Phase, found: [Found], saved: [String], denied: Bool = false) -> String {
        guard saved.isEmpty else { return "" }
        switch phase {
        case .sweeping, .identifying:
            return "Looking for speakers on this network…"
        case .finished:
            let n = found.filter { $0.api == "ok" }.count
            if n == 0, denied { return LocalNetwork.explanation }
            if n == 0 { return "The network scan found no speaker. Add one by its address in Settings, or scan again there." }
            return n == 1 ? "The network scan found a speaker. Click Add next to it in Settings."
                          : "The network scan found \(n) speakers. Click Add next to yours in Settings."
        default:
            return "Add a speaker address in Settings, or scan the network there."
        }
    }
}
