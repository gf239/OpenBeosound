import Foundation

// Which speakers the popover and the Control window act on, and when a network scan saves speakers.
// PairModel, ScanModel, the views and AppDelegate follow this one design:
//
// - The lead is the one saved speaker the controls act on. A secondary reached through another listed
//   speaker belongs to that speaker and never leads. Among the rest, one that answers comes first, then a
//   pair's primary before a single speaker, then the lowest address. Probe order and sides play no part.
// - The lead's group is the lead and the speakers reached through its proxy: its secondary.
// - Volume, mute, listening mode, playback and Standby go to the lead. Bass, treble, Beosonic, directivity,
//   loudness and Say “A” go to the lead's group, Say “Left” and “Right” to that side's speaker in it.
//   No control reaches another saved speaker.
// - While the lead does not answer, every control fails at once: "no speaker is reachable". While its
//   secondary does not answer, the tone controls write the primary and say "primary only: the secondary
//   is not reachable", and Say “A” is refused: "the secondary speaker is not reachable".
// - The tiles show the lead's group; the other speakers are listed under them with their state. The title,
//   the link badge, the listening modes, the right-click header and the menu bar volume follow the lead:
//   another lead has its pair and its modes read on the pass it takes over.
// - A sweep saves a speaker on its own only when it began with no speaker saved and none ever forgotten,
//   and exactly one speaker answered: one speaker, or the primary of one stereo pair. Otherwise it lists
//   what it found, each with Add. Every sweep moves a saved speaker that it finds at a new address.
// - The app sweeps at launch on the same condition, and once more the first time the popover or the
//   Control window opens, if that sweep found no speaker. Forget is final: only Add brings a speaker back.

/// The speakers the controls act on. Pure functions of the list PairModel publishes, in display order.
enum Selection {
    typealias Speaker = PairModel.Speaker

    /// The badge a tone control shows when the primary took the value and its secondary did not answer.
    static let primaryOnly = "primary only: the secondary is not reachable"

    /// True when `speaker` is reached through `host`'s proxy, as a pair's secondary is through its primary.
    static func isBehind(_ speaker: Speaker, _ host: Speaker) -> Bool {
        speaker.base.hasPrefix(host.base + "/proxy/")
    }

    /// The speaker the controls act on; nil only while no speaker is saved.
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
        return (s.online ? 0 : 3) + role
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

    /// The first line of the menu bar icon's menu.
    static func menuHeader(pairName: String?, lead: Speaker?) -> String {
        guard let lead else { return "No speakers" }
        let name = pairName.flatMap { $0.isEmpty ? nil : $0 } ?? (lead.name.isEmpty ? lead.base : lead.name)
        return lead.online ? name : name + " (offline)"
    }

    /// Whether a polling pass reads the stereo pairs and the listening modes: every fourth pass, and while a
    /// speaker answers also when the last read is out of date (`fresh` is false: at a cold start, after no
    /// speaker answered or after a new secondary turned up) or another speaker leads.
    static func readsTopology(tick: Int, anyOnline: Bool, fresh: Bool, lead: String?, lastLead: String?) -> Bool {
        tick % 4 == 1 || (anyOnline && (!fresh || lead != lastLead))
    }

    /// One polling pass in two steps. A base reached through a speaker that is polled too goes second, and
    /// is asked only if that speaker has just answered: the address of a secondary carries its serial number.
    static func probeOrder(_ bases: [String]) -> (first: [String], behind: [String]) {
        let behind = bases.filter { $0.contains("/proxy/") && bases.contains(SpeakerAPI.host(of: $0)) }
        return (bases.filter { !behind.contains($0) }, behind)
    }

    /// Saved addresses that a pair's secondary had on the Wi-Fi before it paired: a scan recorded the
    /// secondary's serial number for them. Never the primary's own address, never a proxied one.
    static func staleAddresses(secondarySerial: String, primary host: String, saved: [String], serials: [String: String]) -> [String] {
        guard !secondarySerial.isEmpty else { return [] }
        return saved.filter { $0 != host && !$0.contains("/") && serials[$0] == secondarySerial }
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

    /// A saved speaker found at a new address, for example after a DHCP lease change: the saved entries
    /// with the old address replaced, its proxied secondary's too. nil when `found` is not one.
    struct Move: Equatable {
        let from: String
        let speakers: [String]
        let serials: [String: String]
    }

    static func move(_ f: Found, saved: [String], serials: [String: String]) -> Move? {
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
        return Move(from: stale, speakers: speakers, serials: moved)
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

    /// What the popover says under "No speakers yet.", from the last sweep. A speaker it found that is saved
    /// gets its tile once the next poll has asked it.
    static func emptyNote(phase: ScanModel.Phase, found: [Found], saved: [String]) -> String {
        switch phase {
        case .sweeping, .identifying:
            return "Looking for speakers on this network…"
        case .finished:
            if found.contains(where: { saved.contains($0.ip) }) { return "A speaker the network scan found is saved." }
            let n = found.filter { $0.api == "ok" }.count
            if n == 0 { return "The network scan found no speaker. Add one by its address in Settings, or scan again there." }
            return n == 1 ? "The network scan found a speaker. Click Add next to it in Settings."
                          : "The network scan found \(n) speakers. Click Add next to yours in Settings."
        default:
            return "Add a speaker address in Settings, or scan the network there."
        }
    }
}
