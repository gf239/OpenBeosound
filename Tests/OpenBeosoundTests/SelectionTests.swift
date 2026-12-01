import Combine
import Foundation
import Testing
@testable import OpenBeosound

/// Which speakers the popover and the Control window act on (Selection.swift), in the setups people have.
@Suite struct SelectionTests {
    typealias Speaker = PairModel.Speaker

    static func speaker(_ base: String, _ name: String, side: PairModel.Side = .unknown,
                        role: PairModel.Role = .standalone, online: Bool = true) -> Speaker {
        Speaker(base: base, name: name, side: side, role: role, online: online, status: online ? "PLAYING" : "OFFLINE")
    }

    static func found(_ ip: String, serial: String = "", api: String = "ok") -> Found {
        Found(ip: ip, name: "Beolab 8", jid: "", serial: serial, model: "Beolab 8", mac: "", api: api)
    }

    /// The README's pair: the primary on the left at 192.168.1.20, the secondary through its proxy.
    static let left = speaker("192.168.1.20", "Beolab 8 Left", side: .left, role: .primary)
    static let right = speaker("192.168.1.20/proxy/12345678", "Beolab 8 Right", side: .right, role: .secondary)

    static func bases(_ list: [Speaker]) -> [String] { list.map(\.base) }

    // — one stereo pair ————————————————————————————————————————————

    @Test func onePair() {
        let list = [Self.left, Self.right]
        let lead = Selection.lead(of: list)
        #expect(lead?.base == Self.left.base)
        #expect(Self.bases(Selection.group(of: lead, in: list)) == Self.bases(list))
        #expect(Selection.others(of: lead, in: list).isEmpty)
        let reach = Selection.reach(lead: lead, group: list)
        #expect(Self.bases(reach?.targets ?? []) == Self.bases(list))
        #expect(reach?.secondaryMissing == false)
        #expect(Selection.outcome(failures: [], secondaryMissing: false) == nil)
        #expect(Selection.testPlan(.left, lead: lead, group: list, paired: true) == .play([Self.left.base]))
        #expect(Selection.testPlan(.right, lead: lead, group: list, paired: true) == .play([Self.right.base]))
        #expect(Selection.testPlan(.both, lead: lead, group: list, paired: true) == .play(Self.bases(list)))
        #expect(Selection.linkBadge(pairName: "Beolab 8", quality: "EXCELLENT", detail: "link healthy", leadOnline: true)
                == Selection.Badge(text: "EXCELLENT", help: "link healthy"))
        #expect(Selection.linkBadge(pairName: "Beolab 8", quality: "GOOD", detail: "", leadOnline: true)?.help
                == "Quality of the wireless link between the two speakers")
        #expect(Selection.menuHeader(pairName: "Beolab 8", lead: lead) == "Beolab 8")
    }

    /// With one pair saved, the new rules pick the speakers the old ones picked, in every state of the
    /// pair whose badge does not change on purpose: both answering, sides swapped, a cold start.
    @Test func onePairPicksWhatItPickedBefore() {
        let swappedLeft = Self.speaker("192.168.1.20/proxy/12345678", "Beolab 8 Right", side: .left, role: .secondary)
        let swappedRight = Self.speaker("192.168.1.20", "Beolab 8 Left", side: .right, role: .primary)
        var cold = Self.speaker("192.168.1.20", "192.168.1.20", online: false)
        cold.status = "CHECKING"
        let saved = Self.speaker("192.168.1.20/proxy/12345678", "192.168.1.20/proxy/12345678", online: false)
        for list in [[Self.left, Self.right], [swappedLeft, swappedRight], [cold], [cold, saved]] {
            // The rules before Selection.swift: the first primary, else the first speaker that answers;
            // the view fell back to the first speaker. Tone writes went to every speaker that answers.
            let before = list.first { $0.role == .primary } ?? list.first { $0.online } ?? list.first
            let lead = Selection.lead(of: list)
            #expect(lead?.base == before?.base)
            let group = Selection.group(of: lead, in: list)
            #expect(Self.bases(group) == Self.bases(list))
            if let reach = Selection.reach(lead: lead, group: group) {
                #expect(Self.bases(reach.targets) == Self.bases(list.filter(\.online)))
            } else {
                #expect(!list.contains(where: { $0.role == .primary }) && !list.contains(where: \.online))
            }
            for side in [PairModel.Side.left, .right] {
                let old = list.first { $0.side == side }
                let plan = Selection.testPlan(side == .left ? .left : .right, lead: lead, group: group, paired: true)
                if let old, old.online { #expect(plan == .play([old.base])) }
            }
        }
    }

    // — one speaker —————————————————————————————————————————————————

    @Test func singleSpeaker() {
        let kitchen = Self.speaker("192.168.1.30", "Kitchen")
        let lead = Selection.lead(of: [kitchen])
        #expect(lead?.base == kitchen.base)
        #expect(Self.bases(Selection.group(of: lead, in: [kitchen])) == [kitchen.base])
        #expect(Selection.others(of: lead, in: [kitchen]).isEmpty)
        #expect(Selection.testPlan(.left, lead: lead, group: [kitchen], paired: false) == .refuse("Left and Right need a stereo pair"))
        #expect(Selection.testPlan(.both, lead: lead, group: [kitchen], paired: false) == .play([kitchen.base]))
        #expect(Selection.linkBadge(pairName: nil, quality: "", detail: "", leadOnline: true) == nil)
        #expect(Selection.menuHeader(pairName: nil, lead: lead) == "Kitchen")
        #expect(Selection.menuHeader(pairName: "", lead: lead) == "Kitchen")
        #expect(Selection.menuHeader(pairName: nil, lead: nil) == "No speakers")
    }

    /// A secondary saved by its proxy path alone, without its primary's address, still leads.
    @Test func secondarySavedAlone() {
        let only = Self.speaker("192.168.1.20/proxy/12345678", "Beolab 8 Right")
        #expect(Selection.lead(of: [only])?.base == only.base)
    }

    /// A secondary listed behind its primary never leads, not even with a better rank than the primary's.
    @Test func aSecondaryBehindItsPrimaryNeverLeads() {
        let primary = Self.speaker("192.168.1.20", "Beolab 8 Left", side: .left, online: false)
        let secondary = Self.speaker("192.168.1.20/proxy/12345678", "Beolab 8 Right", side: .right, role: .standalone)
        let list = [primary, secondary]
        #expect(Selection.lead(of: list)?.base == primary.base)
        #expect(Self.bases(Selection.group(of: primary, in: list)) == Self.bases(list))
        #expect(Selection.others(of: primary, in: list).isEmpty)
    }

    // — two pairs ————————————————————————————————————————————————

    @Test func twoPairs() {
        // Pair one at 192.168.1.30 stands with its primary on the right; pair two at 192.168.1.20 on the left.
        let onePrimary = Self.speaker("192.168.1.30", "Living Right", side: .right, role: .primary)
        let oneSecondary = Self.speaker("192.168.1.30/proxy/11111111", "Living Left", side: .left, role: .secondary)
        let twoPrimary = Self.speaker("192.168.1.20", "Study Left", side: .left, role: .primary)
        let twoSecondary = Self.speaker("192.168.1.20/proxy/22222222", "Study Right", side: .right, role: .secondary)
        let list = [twoPrimary, oneSecondary, twoSecondary, onePrimary]     // display order: left, then right
        let lead = Selection.lead(of: list)
        #expect(lead?.base == twoPrimary.base)                               // the lowest address, whatever the sides
        let group = Selection.group(of: lead, in: list)
        #expect(Self.bases(group) == [twoPrimary.base, twoSecondary.base])
        #expect(Self.bases(Selection.others(of: lead, in: list)) == [oneSecondary.base, onePrimary.base])
        #expect(Self.bases(Selection.reach(lead: lead, group: group)?.targets ?? []) == [twoPrimary.base, twoSecondary.base])
        #expect(Selection.testPlan(.left, lead: lead, group: group, paired: true) == .play([twoPrimary.base]))
        #expect(Selection.testPlan(.right, lead: lead, group: group, paired: true) == .play([twoSecondary.base]))

        // Swap L/R on the leading pair: it still leads.
        var swappedPrimary = twoPrimary, swappedSecondary = twoSecondary
        swappedPrimary.side = .right
        swappedSecondary.side = .left
        #expect(Selection.lead(of: [swappedSecondary, oneSecondary, onePrimary, swappedPrimary])?.base == twoPrimary.base)
        // The probes finish in any order; the lead does not follow them.
        #expect(Selection.lead(of: list.reversed())?.base == twoPrimary.base)

        // The leading pair switched off: the other pair, which answers, leads.
        var offPrimary = twoPrimary, offSecondary = twoSecondary
        offPrimary.online = false
        offSecondary.online = false
        let moved = Selection.lead(of: [offPrimary, oneSecondary, onePrimary, offSecondary])
        #expect(moved?.base == onePrimary.base)
        #expect(Self.bases(Selection.group(of: moved, in: [offPrimary, oneSecondary, onePrimary, offSecondary])) == [oneSecondary.base, onePrimary.base])
    }

    @Test func addressesCompareAsNumbers() {
        #expect(Selection.addressOrder("192.168.1.9", "192.168.1.10"))
        #expect(!Selection.addressOrder("192.168.1.10", "192.168.1.9"))
        #expect(Selection.addressOrder("192.168.1.20", "192.168.1.20/proxy/12345678"))
        let nine = Self.speaker("192.168.1.9", "Nine"), ten = Self.speaker("192.168.1.10", "Ten")
        #expect(Selection.lead(of: [ten, nine])?.base == nine.base)
    }

    // — a pair and another room ———————————————————————————————————————

    @Test func pairPlusAnotherRoom() {
        let kitchen = Self.speaker("192.168.1.11", "Kitchen")
        let primary = Self.speaker("192.168.1.30", "Beolab 8 Left", side: .left, role: .primary)
        let secondary = Self.speaker("192.168.1.30/proxy/12345678", "Beolab 8 Right", side: .right, role: .secondary)
        let list = [primary, kitchen, secondary]
        let lead = Selection.lead(of: list)
        #expect(lead?.base == primary.base)                                  // a pair before a single speaker
        let group = Selection.group(of: lead, in: list)
        #expect(Self.bases(group) == [primary.base, secondary.base])
        #expect(Self.bases(Selection.others(of: lead, in: list)) == [kitchen.base])
        #expect(Self.bases(Selection.reach(lead: lead, group: group)?.targets ?? []) == [primary.base, secondary.base])
        #expect(Selection.testPlan(.both, lead: lead, group: group, paired: true) == .play([primary.base, secondary.base]))

        // The pair switched off after it answered: it keeps its roles, but the room that answers leads.
        var off = primary, offSecondary = secondary
        off.online = false
        offSecondary.online = false
        let switchedOff = [off, kitchen, offSecondary]
        let other = Selection.lead(of: switchedOff)
        #expect(other?.base == kitchen.base)
        #expect(Self.bases(Selection.group(of: other, in: switchedOff)) == [kitchen.base])
        #expect(Self.bases(Selection.others(of: other, in: switchedOff)) == [off.base, offSecondary.base])

        // The pair off since launch, so its roles were never read: the same.
        let unknown = Self.speaker("192.168.1.30", "192.168.1.30", online: false)
        #expect(Selection.lead(of: [kitchen, unknown])?.base == kitchen.base)
    }

    // — the secondary does not answer ————————————————————————————————————

    @Test func secondaryOffline() {
        var gone = Self.right
        gone.online = false
        let list = [Self.left, gone]
        let lead = Selection.lead(of: list)
        #expect(lead?.base == Self.left.base)
        let group = Selection.group(of: lead, in: list)
        let reach = Selection.reach(lead: lead, group: group)
        #expect(Self.bases(reach?.targets ?? []) == [Self.left.base])
        #expect(reach?.secondaryMissing == true)
        #expect(Selection.outcome(failures: [], secondaryMissing: true) == "primary only: the secondary is not reachable")
        #expect(Selection.outcome(failures: ["Beolab 8 Left: no answer within 15 s"], secondaryMissing: true)
                == "Beolab 8 Left: no answer within 15 s · the secondary is not reachable")
        // The badge shows 46 characters before it cuts; this message is never cut.
        #expect(Selection.primaryOnly.count <= 46)
        #expect(ApplyState.failed(Selection.primaryOnly).text == Selection.primaryOnly)
        #expect(Selection.testPlan(.both, lead: lead, group: group, paired: true) == .refuse("the secondary speaker is not reachable"))
        #expect(Selection.testPlan(.right, lead: lead, group: group, paired: true) == .refuse("that speaker is not reachable"))
        #expect(Selection.testPlan(.left, lead: lead, group: group, paired: true) == .play([Self.left.base]))
        #expect(Selection.linkBadge(pairName: "Beolab 8", quality: "DOWN", detail: "the primary reports no secondary", leadOnline: true)?.text == "DOWN")
    }

    // — nothing answers ——————————————————————————————————————————————

    @Test func pairSwitchedOff() {
        var primary = Self.left, secondary = Self.right
        primary.online = false
        secondary.online = false
        let list = [primary, secondary]
        let lead = Selection.lead(of: list)
        #expect(lead?.base == primary.base)
        #expect(Selection.reach(lead: lead, group: list) == nil)
        #expect(Selection.testPlan(.both, lead: lead, group: list, paired: true) == .refuse("no speaker is reachable"))
        #expect(Selection.linkBadge(pairName: "Beolab 8", quality: "EXCELLENT", detail: "link healthy", leadOnline: false)
                == Selection.Badge(text: "DOWN", help: "no speaker of the pair answers"))
        #expect(Selection.menuHeader(pairName: "Beolab 8", lead: lead) == "Beolab 8 (offline)")
        #expect(Selection.menuHeader(pairName: nil, lead: Self.speaker("192.168.1.20", "", online: false)) == "192.168.1.20 (offline)")
    }

    // — one missed probe ——————————————————————————————————————————————

    /// A pair and another room. One missed probe of the primary keeps the pair the lead: its controls fail at
    /// once for that pass instead of acting on the other room. The second miss in a row hands the lead over.
    @Test func theLeadKeepsItsPlaceThroughOneMissedProbe() {
        let kitchen = Self.speaker("192.168.1.11", "Kitchen")
        var primary = Self.speaker("192.168.1.30", "Beolab 8 Left", side: .left, role: .primary)
        var secondary = Self.speaker("192.168.1.30/proxy/12345678", "Beolab 8 Right", side: .right, role: .secondary)
        primary.lastOnline = Date()
        secondary.lastOnline = Date()
        let once = [PairModel.missed(primary), kitchen, PairModel.missed(secondary)]
        let lead = Selection.lead(of: once)
        #expect(lead?.base == primary.base)
        let group = Selection.group(of: lead, in: once)
        #expect(Self.bases(group) == [primary.base, secondary.base])
        #expect(Self.bases(Selection.others(of: lead, in: once)) == [kitchen.base])
        #expect(Selection.reach(lead: lead, group: group) == nil)
        #expect(Selection.testPlan(.both, lead: lead, group: group, paired: true) == .refuse("no speaker is reachable"))
        #expect(Selection.testPlan(.left, lead: lead, group: group, paired: true) == .refuse("that speaker is not reachable"))
        #expect(Selection.menuHeader(pairName: "Beolab 8", lead: lead) == "Beolab 8 (offline)")

        // The second miss in a row: the kitchen, which answers, leads.
        let twice = [PairModel.missed(once[0]), kitchen, PairModel.missed(once[2])]
        #expect(Selection.lead(of: twice)?.base == kitchen.base)

        // A speaker that has not answered since launch has no place to keep, even at a lower address.
        let cold = PairModel.missed(Self.speaker("192.168.1.10", "192.168.1.10", online: false))
        #expect(Selection.lead(of: [cold, kitchen])?.base == kitchen.base)

        // The pair is off and the kitchen leads: one missed probe of the kitchen does not hand the lead to the pair.
        var seen = kitchen
        seen.lastOnline = Date()
        #expect(Selection.lead(of: [twice[0], PairModel.missed(seen), twice[2]])?.base == kitchen.base)
    }

    /// A speaker that misses a probe: CHECKING the first time after launch, OFFLINE once it is the
    /// second miss or the speaker had answered before.
    @Test func missedProbes() {
        let fresh = Speaker(base: "192.168.1.20")
        let once = PairModel.missed(fresh)
        #expect(!once.online && once.failures == 1 && once.status == "CHECKING")
        #expect(PairModel.missed(once).status == "OFFLINE")
        var seen = Self.left
        seen.lastOnline = Date()
        #expect(PairModel.missed(seen).status == "OFFLINE")
    }

    // — a pair at a new address ——————————————————————————————————————————

    @Test func pairAtNewAddress() {
        // The primary moved from 192.168.1.20 to 192.168.1.23 and both addresses are saved.
        var old = Self.left, oldSecondary = Self.right
        old.online = false
        oldSecondary.online = false
        let new = Self.speaker("192.168.1.23", "Beolab 8 Left", side: .left, role: .primary)
        let newSecondary = Self.speaker("192.168.1.23/proxy/12345678", "Beolab 8 Right", side: .right, role: .secondary)
        let list = [old, new, oldSecondary, newSecondary]
        let lead = Selection.lead(of: list)
        #expect(lead?.base == new.base)                                      // the primary that answers
        #expect(Self.bases(Selection.group(of: lead, in: list)) == [new.base, newSecondary.base])
        #expect(Self.bases(Selection.others(of: lead, in: list)) == [old.base, oldSecondary.base])

        // A scan that finds it at the new address moves the saved entries there, the secondary's too.
        let move = ScanPolicy.move(Self.found("192.168.1.23", serial: "87654321"),
                                   saved: ["192.168.1.20", "192.168.1.20/proxy/12345678", "192.168.1.30"],
                                   serials: ["192.168.1.20": "87654321", "192.168.1.30": "11111111"])
        #expect(move == ScanPolicy.Move(from: "192.168.1.20",
                                        speakers: ["192.168.1.23", "192.168.1.23/proxy/12345678", "192.168.1.30"],
                                        serials: ["192.168.1.23": "87654321", "192.168.1.30": "11111111"]))
        // Nothing to move: an unknown serial, no serial, an address already saved, a speaker whose API is silent.
        let saved = ["192.168.1.20"], serials = ["192.168.1.20": "87654321"]
        #expect(ScanPolicy.move(Self.found("192.168.1.23", serial: "11111111"), saved: saved, serials: serials) == nil)
        #expect(ScanPolicy.move(Self.found("192.168.1.23"), saved: saved, serials: serials) == nil)
        #expect(ScanPolicy.move(Self.found("192.168.1.20", serial: "87654321"), saved: saved, serials: serials) == nil)
        #expect(ScanPolicy.move(Self.found("192.168.1.23", serial: "87654321", api: "silent"), saved: saved, serials: serials) == nil)
        // A recorded serial whose address is no longer saved moves nothing.
        #expect(ScanPolicy.move(Self.found("192.168.1.23", serial: "87654321"), saved: ["192.168.1.30"], serials: serials) == nil)
    }

    /// A speaker added by its address while it did not answer has no serial number recorded, so a scan could
    /// not move it. A saved speaker that answers without one is asked for it, once per launch.
    @Test func aSavedSpeakerThatAnswersIsAskedForItsSerialNumber() {
        let added = "192.168.1.20", scanned = "192.168.1.30", secondary = "192.168.1.30/proxy/12345678"
        let saved = [added, scanned, secondary]
        let serials = [scanned: "87654321"]
        // Not one with a serial number, a proxied one or one that is not saved.
        let first = Selection.serialRequests(answered: [added, scanned, secondary, "192.168.1.40"],
                                             saved: saved, serials: serials, asked: [])
        #expect(first.ask == [added])
        #expect(first.asked == [added])
        // Asked once: not again on the next pass, even when it gave none.
        #expect(Selection.serialRequests(answered: [added], saved: saved, serials: serials, asked: first.asked).ask.isEmpty)
        // Forgotten and added again: asked again.
        let forgotten = Selection.serialRequests(answered: [], saved: [scanned], serials: serials, asked: first.asked)
        #expect(forgotten.asked.isEmpty)
        #expect(Selection.serialRequests(answered: [added], saved: saved, serials: serials, asked: forgotten.asked).ask == [added])
        // An empty serial number is none.
        #expect(Selection.serialRequests(answered: [added], saved: saved, serials: [added: ""], asked: []).ask == [added])
        // Recorded only while the address is still saved and still has none.
        #expect(Selection.recordsSerial("12345678", for: added, saved: saved, serials: serials))
        #expect(!Selection.recordsSerial("12345678", for: added, saved: [scanned], serials: serials))
        #expect(!Selection.recordsSerial("12345678", for: added, saved: saved, serials: [added: "11111111"]))
        #expect(!Selection.recordsSerial("", for: added, saved: saved, serials: serials))
    }

    /// Add by address records the serial number the way a scan does, so a later scan can move the speaker.
    @Test func serialNumbers() {
        let jid = "3150.1200298.12345678@products.bang-olufsen.com"
        #expect(Scanner.serialNumber(jid: jid, production: nil) == "12345678")
        #expect(Scanner.serialNumber(jid: jid, production: ["serialNumber": "87654321"]) == "87654321")
        #expect(Scanner.serialNumber(jid: "3150@products.bang-olufsen.com", production: [:]) == "")
    }

    // — polling ———————————————————————————————————————————————————

    /// A secondary is asked for only after its primary answered: its address carries its serial number.
    @Test func secondariesArePolledSecond() {
        let order = Selection.probeOrder(["192.168.1.20", "192.168.1.30", "192.168.1.20/proxy/12345678",
                                          "192.168.1.40/proxy/87654321"])
        #expect(order.first == ["192.168.1.20", "192.168.1.30", "192.168.1.40/proxy/87654321"])   // its primary is not polled
        #expect(order.behind == ["192.168.1.20/proxy/12345678"])
    }

    /// The pairs and the listening modes are read every fourth pass. While a speaker answers, also when the
    /// last read is out of date and on the pass another speaker leads, so the title, the link badge and the
    /// mode chips are the lead's. With one pair the lead does not change, so its schedule is the one it had.
    @Test func topologyIsReadWhenAnotherSpeakerLeads() {
        let pair = "192.168.1.20", kitchen = "192.168.1.11"
        #expect((1...8).filter { Selection.readsTopology(tick: $0, anyOnline: true, fresh: true, cameUp: false, lead: pair, lastLead: pair) } == [1, 5])
        #expect(Selection.readsTopology(tick: 2, anyOnline: true, fresh: false, cameUp: false, lead: pair, lastLead: pair))
        // The pair stops answering and the kitchen, which answers, leads: read at once, and again when the pair is back.
        #expect(Selection.readsTopology(tick: 2, anyOnline: true, fresh: true, cameUp: false, lead: kitchen, lastLead: pair))
        #expect(Selection.readsTopology(tick: 3, anyOnline: true, fresh: true, cameUp: false, lead: pair, lastLead: kitchen))
        // Nothing answers: every fourth pass only.
        #expect(!Selection.readsTopology(tick: 2, anyOnline: false, fresh: false, cameUp: false, lead: kitchen, lastLead: pair))
        #expect(Selection.readsTopology(tick: 5, anyOnline: false, fresh: false, cameUp: false, lead: pair, lastLead: pair))
    }

    /// Saved: a single speaker at a lower address, and a pair that is switched on after it. Until its
    /// association is read the primary is a standalone speaker and the single speaker leads, so it is read on
    /// the pass the primary first answers.
    @Test func aSpeakerThatComesUpHasItsPairReadAtOnce() {
        let saved = ["192.168.1.11", "192.168.1.30"]
        let kitchen = Self.speaker("192.168.1.11", "Kitchen")
        let off = PairModel.missed(PairModel.missed(Self.speaker("192.168.1.30", "192.168.1.30", online: false)))
        let back = Self.speaker("192.168.1.30", "Beolab 8 Left")
        #expect(Selection.lead(of: [kitchen, back])?.base == kitchen.base)
        #expect(Selection.cameUp([kitchen, back], previous: [kitchen, off], saved: saved))
        #expect(Selection.readsTopology(tick: 2, anyOnline: true, fresh: true, cameUp: true, lead: kitchen.base, lastLead: kitchen.base))
        // On the next pass nothing came up, and the usual schedule applies.
        #expect(!Selection.cameUp([kitchen, back], previous: [kitchen, back], saved: saved))
        #expect(!Selection.readsTopology(tick: 3, anyOnline: true, fresh: true, cameUp: false, lead: kitchen.base, lastLead: kitchen.base))
        // A speaker asked for the first time has not answered before.
        #expect(Selection.cameUp([kitchen], previous: [], saved: saved))
        // A secondary found through its primary is not a saved speaker, and one that does not answer has not come up.
        let secondary = Self.speaker("192.168.1.30/proxy/12345678", "Beolab 8 Right", role: .secondary)
        #expect(!Selection.cameUp([kitchen, back, secondary], previous: [kitchen, back], saved: saved))
        #expect(!Selection.cameUp([kitchen, off], previous: [kitchen, off], saved: saved))
    }

    /// Forget on the pair while no other speaker answers, so no topology read follows: its name, link grade
    /// and modes go on that pass all the same.
    @Test func aForgottenPairGoesAtOnce() {
        let pair = "192.168.1.20", kitchen = "192.168.1.30"
        #expect(Selection.dropsTopology(pairBase: pair, topologyLead: pair, saved: [kitchen]))
        #expect(Selection.dropsTopology(pairBase: nil, topologyLead: pair, saved: [kitchen]))
        #expect(Selection.dropsTopology(pairBase: pair, topologyLead: kitchen, saved: [kitchen]))
        #expect(!Selection.dropsTopology(pairBase: pair, topologyLead: pair, saved: [pair, kitchen]))
        #expect(!Selection.dropsTopology(pairBase: nil, topologyLead: kitchen, saved: [kitchen]))
        #expect(!Selection.dropsTopology(pairBase: nil, topologyLead: nil, saved: []))
    }

    /// A listening mode read back from a speaker that no longer leads is not shown on the new lead's chips.
    @Test func aModeConfirmedByAnotherSpeakerIsNotShown() {
        let kitchen = Self.speaker("192.168.1.30", "Kitchen")
        #expect(Selection.confirmsMode(from: Self.left.base, lead: Self.left))
        #expect(!Selection.confirmsMode(from: Self.left.base, lead: kitchen))
        #expect(!Selection.confirmsMode(from: Self.left.base, lead: nil))
    }

    /// The saved addresses whose recorded serial number is a pair's secondary's: never the primary's own
    /// address, never a proxied one, never one without a serial number.
    @Test func secondarysOldAddress() {
        let saved = ["192.168.1.20", "192.168.1.21", "192.168.1.20/proxy/12345678"]
        let serials = ["192.168.1.20": "87654321", "192.168.1.21": "12345678"]
        #expect(Selection.staleAddresses(secondarySerial: "12345678", primary: "192.168.1.20", saved: saved, serials: serials) == ["192.168.1.21"])
        #expect(Selection.staleAddresses(secondarySerial: "87654321", primary: "192.168.1.20", saved: saved, serials: serials).isEmpty)
        #expect(Selection.staleAddresses(secondarySerial: "", primary: "192.168.1.20", saved: saved, serials: ["192.168.1.21": ""]).isEmpty)
    }

    /// The address a speaker had on the Wi-Fi before it became a pair's secondary stays saved. It is set aside
    /// while the primary lists that secondary, whether or not the secondary answers, and used again after Unpair.
    @Test func aSecondarysOldAddressIsSetAsideWhileItIsPaired() {
        let primary = "192.168.1.20", old = "192.168.1.21", kitchen = "192.168.1.30"
        let saved = [primary, old, kitchen]
        let serials = [primary: "87654321", old: "12345678", kitchen: "11111111"]
        let aside = Selection.setAside([:], reads: [primary: "12345678", kitchen: ""], answered: [primary, kitchen],
                                       saved: saved, serials: serials)
        #expect(aside == [old: primary])
        #expect(Selection.inUse(saved, setAside: aside) == [primary, kitchen])
        #expect(Selection.inUse(saved, setAside: [:]) == saved)
        // A secondary saved by its proxy path behind a set-aside address is set aside with it.
        #expect(Selection.inUse(saved + [old + "/proxy/87654321"], setAside: aside) == [primary, kitchen])
        // Kept on passes without a read, on reads that do not reach that primary's association, and while it
        // still lists the secondary.
        #expect(Selection.setAside(aside, reads: [:], answered: [], saved: saved, serials: serials) == aside)
        #expect(Selection.setAside(aside, reads: [kitchen: ""], answered: [kitchen], saved: saved, serials: serials) == aside)
        #expect(Selection.setAside(aside, reads: [primary: "12345678"], answered: [primary], saved: saved, serials: serials) == aside)
        // Released after Unpair, when the primary pairs with another speaker, or once either address is forgotten.
        #expect(Selection.setAside(aside, reads: [primary: ""], answered: [primary], saved: saved, serials: serials).isEmpty)
        #expect(Selection.setAside(aside, reads: [primary: "99999999"], answered: [primary], saved: saved, serials: serials).isEmpty)
        #expect(Selection.setAside(aside, reads: [:], answered: [], saved: [old, kitchen], serials: serials).isEmpty)
        #expect(Selection.setAside(aside, reads: [:], answered: [], saved: [primary, kitchen], serials: serials).isEmpty)
        // A secondary is not on the Wi-Fi: a speaker that answers at the address releases it, even while the
        // primary's association still lists that serial number, and an address that answers is not set aside.
        #expect(Selection.setAside(aside, reads: [:], answered: [old], saved: saved, serials: serials).isEmpty)
        #expect(Selection.setAside(aside, reads: [primary: "12345678"], answered: [primary, old], saved: saved, serials: serials).isEmpty)
        #expect(Selection.setAside([:], reads: [primary: "12345678"], answered: [primary, old], saved: saved, serials: serials).isEmpty)
        // Paired again the other way round, once the old address is used again: the first primary's is set aside.
        #expect(Selection.setAside([:], reads: [old: "87654321"], answered: [old], saved: saved, serials: serials) == [primary: old])
    }

    /// A set-aside address is asked only once its primary stops answering: the pair may have been set up again
    /// the other way round, with the speaker at that address as the primary, back on the Wi-Fi.
    @Test func aSetAsideAddressIsAskedOnlyWhileItsPrimaryIsSilent() {
        let primary = "192.168.1.20", old = "192.168.1.21"
        let aside = [old: primary]
        var seen = Self.speaker(primary, "Beolab 8 Left", side: .left, role: .primary)
        seen.lastOnline = Date()
        #expect(Selection.asksAside(aside, previous: [seen]).isEmpty)
        // One missed probe is not enough, as for the lead (Selection.countsAsAnswering); the second is.
        let once = PairModel.missed(seen)
        #expect(Selection.asksAside(aside, previous: [once]).isEmpty)
        #expect(Selection.asksAside(aside, previous: [PairModel.missed(once)]) == [old])
        // At launch the primary is asked first; off since launch, it has missed once and counts as silent.
        #expect(Selection.asksAside(aside, previous: []).isEmpty)
        #expect(Selection.asksAside(aside, previous: [PairModel.missed(Speaker(base: primary))]) == [old])
        // A primary that is set aside itself does not answer on the Wi-Fi either.
        #expect(Selection.asksAside([old: primary, primary: "192.168.1.30"], previous: []) == [old])
    }

    // — when a scan saves speakers ————————————————————————————————————————

    @Test func firstRun() {
        #expect(ScanPolicy.firstRun(saved: [], forgot: false))
        #expect(!ScanPolicy.firstRun(saved: [], forgot: true))                // Forget is final
        #expect(!ScanPolicy.firstRun(saved: ["192.168.1.20"], forgot: false))
    }

    @Test func aFirstScanSavesOnlyALoneSpeaker() {
        let one = Self.found("192.168.1.20", serial: "12345678")
        #expect(ScanPolicy.onlySpeaker([one])?.ip == one.ip)
        #expect(ScanPolicy.onlySpeaker([one, Self.found("192.168.1.21", api: "silent")])?.ip == one.ip)
        #expect(ScanPolicy.onlySpeaker([one, Self.found("192.168.1.30")]) == nil)
        #expect(ScanPolicy.onlySpeaker([]) == nil)
    }

    @Test func theLaunchSweepIsRepeatedOnce() {
        let nothing: [Found] = []
        #expect(ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .finished, found: nothing))
        #expect(ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .failed("no network"), found: nothing))
        #expect(!ScanPolicy.retriesLaunchSweep(armed: false, saved: [], forgot: false, phase: .finished, found: nothing))
        #expect(!ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .sweeping, found: nothing))
        #expect(!ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .stopped, found: nothing))
        #expect(!ScanPolicy.retriesLaunchSweep(armed: true, saved: ["192.168.1.20"], forgot: false, phase: .finished, found: nothing))
        #expect(!ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: true, phase: .finished, found: nothing))
        // It found speakers but saved none, as there were two: scanning again would change nothing.
        let two = [Self.found("192.168.1.20"), Self.found("192.168.1.30")]
        #expect(!ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .finished, found: two))
        #expect(ScanPolicy.retriesLaunchSweep(armed: true, saved: [], forgot: false, phase: .finished,
                                              found: [Self.found("192.168.1.21", api: "silent")]))
    }

    @Test func whatThePopoverSaysWithoutSpeakers() {
        #expect(ScanPolicy.emptyNote(phase: .sweeping, found: [], saved: []) == "Looking for speakers on this network…")
        #expect(ScanPolicy.emptyNote(phase: .identifying, found: [], saved: []) == "Looking for speakers on this network…")
        #expect(ScanPolicy.emptyNote(phase: .finished, found: [], saved: [])
                == "The network scan found no speaker. Add one by its address in Settings, or scan again there.")
        // Found and not saved, for example forgotten after the sweep saved it: Add brings it back.
        #expect(ScanPolicy.emptyNote(phase: .finished, found: [Self.found("192.168.1.20")], saved: [])
                == "The network scan found a speaker. Click Add next to it in Settings.")
        #expect(ScanPolicy.emptyNote(phase: .finished, found: [Self.found("192.168.1.20"), Self.found("192.168.1.30"), Self.found("192.168.1.40")], saved: [])
                == "The network scan found 3 speakers. Click Add next to yours in Settings.")
        #expect(ScanPolicy.emptyNote(phase: .idle, found: [], saved: []) == "Add a speaker address in Settings, or scan the network there.")
        #expect(ScanPolicy.emptyTitle(saved: []) == "No speakers yet.")
        // Speakers are saved and the first pass has not reported them yet, at launch or just after a sweep
        // saved one: the popover says it is asking them, and has no step to suggest.
        #expect(ScanPolicy.emptyTitle(saved: ["192.168.1.20"]) == "Asking the saved speaker…")
        #expect(ScanPolicy.emptyTitle(saved: ["192.168.1.20", "192.168.1.30"]) == "Asking the saved speakers…")
        #expect(ScanPolicy.emptyNote(phase: .idle, found: [], saved: ["192.168.1.20"]) == "")
        #expect(ScanPolicy.emptyNote(phase: .finished, found: [Self.found("192.168.1.20")], saved: ["192.168.1.20"]) == "")
    }

    /// The popover is sized when it opens. When the first speakers arrive while it is shown, the controls
    /// replace the much shorter empty state, and the mode card follows once the modes are read: it is
    /// measured again at each, and only then.
    @Test func thePopoverIsMeasuredAgainWhenTheFirstSpeakersArrive() {
        let speakers = PassthroughSubject<[Speaker], Never>()
        let modes = PassthroughSubject<[(id: Int, name: String)], Never>()
        var sent = 0
        let watch = AppDelegate.popoverGrows(speakers: speakers, modes: modes).sink { sent += 1 }
        defer { watch.cancel() }
        speakers.send([])
        modes.send([])
        #expect(sent == 0)
        speakers.send([Self.left])
        #expect(sent == 1)
        speakers.send([Self.left, Self.right])
        #expect(sent == 1)
        modes.send([(id: 1, name: "Music"), (id: 2, name: "Movie")])
        #expect(sent == 2)
        modes.send([(id: 1, name: "Music")])
        #expect(sent == 2)
        // Another lead: no modes until its own are read, then its card.
        modes.send([])
        modes.send([(id: 100, name: "Optimised")])
        #expect(sent == 3)
        speakers.send([])
        speakers.send([Self.left])
        #expect(sent == 4)
    }
}
