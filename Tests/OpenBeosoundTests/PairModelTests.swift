import Foundation
import Testing
@testable import OpenBeosound

/// PairModel's polling passes against speakers that answer from a table: no request leaves the process, the
/// settings are kept in memory and the log lines are collected here.
@MainActor @Suite struct PairModelTests {
    typealias Speaker = PairModel.Speaker

    /// Settings kept in memory instead of UserDefaults.
    final class Memory: SettingsStore {
        private var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
        func removeObject(forKey key: String) { values[key] = nil }
    }

    /// The log lines a model wrote.
    final class Lines {
        var all: [String] = []
        func count(_ text: String) -> Int { all.filter { $0.contains(text) }.count }
    }

    /// Speakers that answer from a table. A base, or "<base> <path>", in `silent` does not answer. A delay for
    /// the path "serial number" holds back the answer to a request for the serial number.
    final class Speakers: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: Any] = [:]
        private var silentKeys: Set<String> = []
        private var delays: [String: Double] = [:]
        private var serialNumbers: [String: String] = [:]
        private var sent: [String] = []          // "GET <base> <path>", "POST <base> <path>", …
        private var serialAsks: [String] = []
        private var serialAnswers = 0

        var silent: Set<String> {
            get { lock.withLock { silentKeys } }
            set { lock.withLock { silentKeys = newValue } }
        }
        var requests: [String] { lock.withLock { sent } }
        var writes: [String] { requests.filter { !$0.hasPrefix("GET ") } }
        var serialRequests: [String] { lock.withLock { serialAsks } }
        var serialsAnswered: Int { lock.withLock { serialAnswers } }
        func requests(to base: String) -> [String] { requests.filter { $0.split(separator: " ")[1] == base } }

        func answer(_ base: String, _ path: String, _ value: Any) { lock.withLock { answers["\(base) \(path)"] = value } }
        func delay(_ base: String, _ path: String, _ seconds: Double) { lock.withLock { delays["\(base) \(path)"] = seconds } }
        func serialNumber(_ base: String, _ serial: String) { lock.withLock { serialNumbers[base] = serial } }

        static var playing: [String: Any] {
            ["volume": ["level": ["level": 30], "muted": ["muted": false]], "playback": ["state": ["value": "started"]]]
        }
        static var modes: [[String: Any]] {
            [["id": 1, "name": "Music"], ["id": 2, "name": "Movie"], ["id": 3, "name": "Speech"]]
        }

        /// A single speaker that plays, in listening mode `active`.
        func single(_ base: String, _ name: String, active: Int = 1) {
            answer(base, "state", Self.playing)
            answer(base, "beolink/self", ["friendlyName": name])
            answer(base, "speakerlink/association", ["type": "standalone"])
            answer(base, "sound/listening-modes", Self.modes)
            answer(base, "sound/listening-modes/active", ["id": active])
        }

        /// A stereo pair: its primary at `primary` on the left, the secondary with serial number `serial`
        /// through the primary's proxy on the right.
        func pair(_ primary: String, _ name: String, secondary serial: String, active: Int = 1) {
            single(primary, "Beolab 8 Left", active: active)
            answer(primary, "speakerlink/association", ["type": "stereo", "name": name,
                                                        "primary": ["channel": "left", "name": "Left"],
                                                        "secondary": ["channel": "right", "serialNumber": serial]])
            answer(primary, "speakerlink/status", ["speakers": [["health": "good"]]])
            answer("\(primary)/proxy/\(serial)", "state", Self.playing)
            answer("\(primary)/proxy/\(serial)", "beolink/self", ["friendlyName": "Beolab 8 Right"])
        }

        var link: PairModel.Link {
            PairModel.Link(json: { base, path, _ in try await self.get(base, path) },
                           send: { base, method, path, _, _ in try self.write(base, method, path) },
                           serialNumber: { base in await self.serial(base) })
        }

        private func get(_ base: String, _ path: String) async throws -> Any? {
            let (answer, wait) = lock.withLock { () -> (Any?, Double) in
                sent.append("GET \(base) \(path)")
                let off = silentKeys.contains(base) || silentKeys.contains("\(base) \(path)")
                return (off ? nil : answers["\(base) \(path)"], delays["\(base) \(path)"] ?? 0)
            }
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard let answer else { throw APIError(method: "GET", path: path, status: 0, message: "no answer") }
            return answer
        }

        private func write(_ base: String, _ method: String, _ path: String) throws {
            try lock.withLock {
                sent.append("\(method) \(base) \(path)")
                guard !silentKeys.contains(base) else { throw APIError(method: method, path: path, status: 0, message: "no answer") }
                // A listening mode that is activated is the active one from then on.
                let parts = path.split(separator: "/")
                if parts.count == 4, parts[1] == "listening-modes", parts[3] == "activate", let id = Int(parts[2]) {
                    answers["\(base) sound/listening-modes/active"] = ["id": id]
                }
            }
        }

        private func serial(_ base: String) async -> String? {
            let (serial, wait) = lock.withLock { () -> (String?, Double) in
                serialAsks.append(base)
                return (serialNumbers[base], delays["\(base) serial number"] ?? 0)
            }
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            lock.withLock { serialAnswers += 1 }
            return serial
        }
    }

    /// A model of its own, with `saved` and `serials` in memory, or with `settings` as an earlier launch left them.
    static func model(_ speakers: Speakers, saved: [String], serials: [String: String] = [:],
                      settings: Settings? = nil) -> (PairModel, Settings, Lines) {
        let settings = settings ?? Settings(store: Memory())
        if settings.speakers.isEmpty {
            settings.speakers = saved
            settings.serials = serials
        }
        let lines = Lines()
        return (PairModel(link: speakers.link, settings: settings, log: { text, _ in lines.all.append(text) }), settings, lines)
    }

    static func bases(_ list: [Speaker]) -> [String] { list.map(\.base) }

    static func applied(_ state: ApplyState?) -> Bool {
        if case .applied = state { return true }
        return false
    }

    /// Gives the model's own tasks the main actor until `done` holds, for at most `seconds`.
    static func wait(_ seconds: Double = 3, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    static let kitchen = "192.168.1.11", primary = "192.168.1.20", old = "192.168.1.21", pairAt = "192.168.1.30"

    // — one missed probe ——————————————————————————————————————————————

    /// The primary misses one probe on a pass that reads the topology while the kitchen's association
    /// answers. The pair keeps its name, link grade, modes and secondary; the controls fail at once.
    @Test func oneMissedProbeOnATopologyPassKeepsThePair() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, lines) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        let group = [Self.pairAt, Self.pairAt + "/proxy/12345678"]
        for _ in 1...4 { await model.refresh() }        // passes 1 and 2 read the pair; pass 5 reads it again
        #expect(model.pairName == "Living Room")
        #expect(Self.bases(model.group) == group)
        let before = lines.all.count

        fake.silent = [Self.pairAt]
        await model.refresh()
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.lead?.online == false)
        #expect(model.pairName == "Living Room")
        #expect(model.linkQuality == "EXCELLENT")
        #expect(model.modes.count == 3)
        #expect(model.activeModeID == 1)
        #expect(Self.bases(model.group) == group)
        // The controls need a lead that answered on this pass: they fail at once and send nothing.
        let writes = fake.writes.count
        model.setVolume(10)
        model.activateMode(2)
        #expect(model.apply["volume"] == .failed("no speaker is reachable"))
        #expect(model.apply["mode"] == .failed("no speaker is reachable"))
        #expect(fake.writes.count == writes)

        fake.silent = []
        await model.refresh()
        #expect(Self.bases(model.group) == group)
        #expect(model.group.allSatisfy { $0.online })
        #expect(model.pairName == "Living Room")
        #expect(lines.all.dropFirst(before).allSatisfy { !$0.contains("stereo pair") })
    }

    // — a pass the user asked for ——————————————————————————————————————————

    /// The full panel changed the listening mode and swapped the sides. Refresh now, and opening the popover, read
    /// both at once, not on the next fourth pass.
    @Test func refreshNowReadsThePairAndTheModes() async {
        let fake = Speakers()
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.pairAt])
        for _ in 1...2 { await model.refresh() }
        #expect(model.lead?.side == .left)
        fake.answer(Self.pairAt, "sound/listening-modes/active", ["id": 2])
        fake.answer(Self.pairAt, "speakerlink/association", ["type": "stereo", "name": "Living Room",
                                                             "primary": ["channel": "right", "name": "Right"],
                                                             "secondary": ["channel": "left", "serialNumber": "12345678"]])
        await model.refresh()                               // the third pass reads neither
        #expect(model.activeModeID == 1)
        model.refreshNow()
        await Self.wait { model.activeModeID == 2 }
        #expect(model.activeModeID == 2)
        #expect(model.lead?.side == .right)
    }

    /// The link status that does not answer once says nothing about the link; an answer without a secondary does.
    @Test func aSilentLinkStatusKeepsTheLastGrade() async {
        let fake = Speakers()
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.pairAt])
        for _ in 1...4 { await model.refresh() }
        #expect(model.linkQuality == "EXCELLENT")
        fake.silent = [Self.pairAt + " speakerlink/status"]
        await model.refresh()                               // the fifth pass reads the pair
        #expect(model.linkQuality == "EXCELLENT")
        fake.silent = []
        fake.answer(Self.pairAt, "speakerlink/status", ["speakers": [[String: Any]]()])
        for _ in 6...9 { await model.refresh() }
        #expect(model.linkQuality == "DOWN")
    }

    // — a value that reached one speaker of the pair ————————————————————————————

    private static func playing(bass: Int) -> [String: Any] {
        Speakers.playing.merging(["soundSettings": ["adjustments": ["bass": bass]]]) { $1 }
    }

    /// The secondary misses a bass setting. The slider keeps the value the primary took, and Retry sends it to both.
    @Test func retrySendsAToneSettingThatMissedTheSecondary() async {
        let fake = Speakers()
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let secondary = Self.pairAt + "/proxy/12345678"
        let (model, _, _) = Self.model(fake, saved: [Self.pairAt])
        for _ in 1...2 { await model.refresh() }
        fake.silent = [secondary]
        await model.refresh()
        fake.answer(Self.pairAt, "state", Self.playing(bass: 3))
        model.setBass(3)
        #expect(!model.canRetry("bass"))
        await Self.wait { model.pending.bass == nil }
        #expect(model.apply["bass"] == .failed(Selection.primaryOnly))
        #expect(model.lead?.bass == 3)
        #expect(model.canRetry("bass"))

        fake.silent = []
        fake.answer(secondary, "state", Self.playing(bass: 3))
        await model.refresh()
        let before = fake.writes.count
        model.retry("bass")
        await Self.wait { Self.applied(model.apply["bass"]) }
        #expect(Set(fake.writes.dropFirst(before)) == ["PUT \(Self.pairAt) sound/settings/adjustments/bass",
                                                      "PUT \(secondary) sound/settings/adjustments/bass"])
        #expect(Self.applied(model.apply["bass"]))
        #expect(!model.canRetry("bass"))
    }

    // — a secondary's old address ———————————————————————————————————————

    /// Both speakers were saved before they paired. The secondary's old address is set aside on the pass that
    /// first reads the pair, before that pass shows anything, and it stays saved with its serial number.
    @Test func aSecondarysOldAddressIsNeverShown() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let serials = [Self.primary: "87654321", Self.old: "12345678"]
        let (model, settings, lines) = Self.model(fake, saved: [Self.primary, Self.old], serials: serials)
        await model.refresh()
        #expect(settings.setAside == [Self.old: Self.primary])
        #expect(!Self.bases(model.speakers).contains(Self.old))
        #expect(settings.speakers == [Self.primary, Self.old])
        #expect(settings.serials == serials)
        #expect(settings.speakersInUse == [Self.primary])
        // While the primary answers, the address is not asked, and the log has one line about it.
        let asked = fake.requests(to: Self.old).count
        for _ in 2...12 { await model.refresh() }
        #expect(fake.requests(to: Self.old).count == asked)
        #expect(!Self.bases(model.speakers).contains(Self.old))
        #expect(lines.count("is set aside") == 1)
        #expect(lines.count("no longer set aside") == 0)
    }

    /// The address stays set aside across launches: a launch does not show it, not even while the pair is
    /// off at the wall. It is asked only once the primary has not answered.
    @Test func aSetAsideAddressIsNotShownAtLaunch() async {
        let store = Memory()
        let earlier = Settings(store: store)
        earlier.speakers = [Self.primary, Self.old]
        earlier.serials = [Self.primary: "87654321", Self.old: "12345678"]
        earlier.setAside = [Self.old: Self.primary]
        let settings = Settings(store: store)            // the next launch reads what the last one wrote
        #expect(settings.setAside == [Self.old: Self.primary])
        #expect(settings.speakersInUse == [Self.primary])

        let off = Speakers()
        let (model, _, _) = Self.model(off, saved: [], settings: settings)
        for _ in 1...3 {
            await model.refresh()
            #expect(Self.bases(model.speakers) == [Self.primary])
        }
        #expect(off.requests(to: Self.old).count == 2)
        #expect(settings.setAside == [Self.old: Self.primary])

        let on = Speakers()
        on.pair(Self.primary, "Living Room", secondary: "12345678")
        let (again, _, lines) = Self.model(on, saved: [], settings: settings)
        for _ in 1...3 { await again.refresh() }
        #expect(on.requests(to: Self.old).isEmpty)
        #expect(Self.bases(again.speakers) == [Self.primary, Self.primary + "/proxy/12345678"])
        #expect(lines.count("set aside") == 0)
    }

    /// Unpair, then pair again the other way round before the app has read the first primary on its own:
    /// the speaker at the set-aside address is the primary now, back on the Wi-Fi. Once the old primary has
    /// missed two probes, the address is asked, answers and is used again; the old primary's is set aside.
    @Test func aSpeakerBackAtASetAsideAddressIsUsedAgain() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, lines) = Self.model(fake, saved: [Self.primary, Self.old],
                                                  serials: [Self.primary: "87654321", Self.old: "12345678"])
        for _ in 1...3 { await model.refresh() }
        #expect(settings.setAside == [Self.old: Self.primary])

        fake.silent = [Self.primary]
        fake.pair(Self.old, "Living Room", secondary: "87654321")
        for _ in 1...3 { await model.refresh() }        // two misses, then the address is asked
        #expect(model.lead?.base == Self.old)
        #expect(model.pairName == "Living Room")
        #expect(settings.setAside == [Self.primary: Self.old])
        // Neither the old primary nor the secondary reached through it is shown.
        #expect(!Self.bases(model.speakers).contains { SpeakerAPI.host(of: $0) == Self.primary })
        #expect(lines.count("\(Self.old) is no longer set aside") == 1)
        #expect(lines.count("\(Self.primary) is set aside") == 1)
        await model.refresh()
        #expect(Self.bases(model.group) == [Self.old, Self.old + "/proxy/87654321"])
        #expect(settings.speakers == [Self.primary, Self.old])
    }

    /// Right after pairing, the secondary still answers on the Wi-Fi for a while, and an association may still
    /// list a speaker that is back on the Wi-Fi. An address where a speaker answers is not set aside.
    @Test func anAddressWhereASpeakerStillAnswersIsNotSetAside() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        fake.single(Self.old, "Beolab 8 Right")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary, Self.old],
                                              serials: [Self.primary: "87654321", Self.old: "12345678"])
        await model.refresh()
        #expect(settings.setAside.isEmpty)
        #expect(Self.bases(model.others) == [Self.old])
        // Once it has left the Wi-Fi, the next read sets it aside.
        fake.silent = [Self.old]
        for _ in 2...5 { await model.refresh() }
        #expect(settings.setAside == [Self.old: Self.primary])
        #expect(model.others.isEmpty)
    }

    /// A primary that becomes the secondary of a speaker at another saved address, set aside on a pass where
    /// it missed only its first probe: the secondary it had is not asked again, as its address carries that
    /// secondary's serial number to an address that is no primary now.
    @Test func aSetAsideAddressTakesItsSecondaryWithIt() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "11111111")
        fake.single(Self.old, "Beolab 8 Right")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary, Self.old],
                                              serials: [Self.primary: "87654321", Self.old: "12345678"])
        for _ in 1...4 { await model.refresh() }
        let behind = Self.primary + "/proxy/11111111"
        #expect(Self.bases(model.group) == [Self.primary, behind])

        fake.silent = [Self.primary]
        fake.pair(Self.old, "Study", secondary: "87654321")
        await model.refresh()                               // pass 5 reads the topology
        #expect(settings.setAside == [Self.primary: Self.old])
        #expect(!Self.bases(model.speakers).contains { SpeakerAPI.host(of: $0) == Self.primary })
        let asked = fake.requests(to: behind).count
        for _ in 1...3 { await model.refresh() }
        #expect(fake.requests(to: behind).count == asked)
        #expect(model.lead?.base == Self.old)
    }

    /// After Unpair the primary's association lists no secondary: the address is used again, and the speaker
    /// that is back on the Wi-Fi there is shown under the other speakers.
    @Test func anAddressIsUsedAgainAfterUnpair() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, lines) = Self.model(fake, saved: [Self.primary, Self.old],
                                                  serials: [Self.primary: "87654321", Self.old: "12345678"])
        for _ in 1...2 { await model.refresh() }
        #expect(settings.setAside == [Self.old: Self.primary])

        fake.answer(Self.primary, "speakerlink/association", ["type": "standalone"])
        fake.silent = [Self.primary + "/proxy/12345678"]
        fake.single(Self.old, "Beolab 8 Right")
        for _ in 3...6 { await model.refresh() }          // pass 5 reads the association
        #expect(settings.setAside.isEmpty)
        #expect(model.lead?.base == Self.primary)
        #expect(Self.bases(model.others) == [Self.old])
        #expect(model.others.first?.online == true)
        #expect(lines.count("\(Self.old) is no longer set aside") == 1)
    }

    /// Forget on the primary: the secondary's old address is a saved speaker again on the next pass.
    @Test func forgettingThePrimaryBringsBackTheOldAddress() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary, Self.old],
                                              serials: [Self.primary: "87654321", Self.old: "12345678"])
        await model.refresh()
        #expect(settings.setAside == [Self.old: Self.primary])
        settings.forget(Self.primary)
        await model.refresh()
        #expect(settings.setAside.isEmpty)
        #expect(settings.speakersInUse == [Self.old])
        #expect(Self.bases(model.speakers) == [Self.old])
    }

    // — the pair and the modes follow the lead ————————————————————————————————

    /// Until the first pass reports the saved speaker, the first line of the menu says what the popover says.
    /// A set-aside address is not one of the speakers it asks.
    @Test func theMenuAsksTheSavedSpeakerUntilTheFirstPass() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        let (model, settings, _) = Self.model(fake, saved: [Self.kitchen])
        #expect(model.menuHeader == "Asking the saved speaker…")
        #expect(model.menuHeader == ScanPolicy.emptyTitle(saved: settings.speakersInUse))
        await model.refresh()
        #expect(model.menuHeader == "Kitchen")

        let paired = Settings(store: Memory())
        paired.speakers = [Self.primary, Self.old]
        paired.serials = [Self.primary: "87654321", Self.old: "12345678"]
        paired.setAside = [Self.old: Self.primary]
        let (pair, _, _) = Self.model(Speakers(), saved: [], settings: paired)
        #expect(pair.menuHeader == "Asking the saved speaker…")
    }

    /// Forget on the pair while the other saved speaker does not answer: no topology read follows, and the
    /// pair's name, link grade and modes go on that pass all the same.
    @Test func aForgottenPairGoesOnTheNextPass() async {
        let fake = Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary, Self.pairAt])
        for _ in 1...2 { await model.refresh() }
        #expect(model.pairName == "Living Room")
        #expect(model.modes.count == 3)
        settings.forget(Self.primary)
        await model.refresh()
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.pairName == nil)
        #expect(model.linkQuality.isEmpty && model.linkDetail.isEmpty)
        #expect(model.modes.isEmpty)
        #expect(model.activeModeID == nil)
    }

    /// The kitchen, at a lower address, answers first. The pair is switched on after it, and leads on the pass
    /// it first answers, not up to three passes later.
    @Test func aPairThatComesUpAfterASingleSpeakerLeadsAtOnce() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        await model.refresh()
        #expect(model.lead?.base == Self.kitchen)
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        await model.refresh()
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.pairName == "Living Room")
    }

    /// A mode is written to the pair, and the kitchen takes over the lead before the pair reports it back.
    /// The write's chip and badge go with the pair's chips, and the pair's confirmation changes neither the
    /// kitchen's chips nor the badge.
    @Test func aModeConfirmedByTheOldLeadIsNotShown() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen", active: 3)
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        for _ in 1...3 { await model.refresh() }
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.activeModeID == 1)
        let readBack = "GET \(Self.pairAt) sound/listening-modes/active"
        let reads = fake.requests.filter { $0 == readBack }.count

        model.activateMode(2)
        #expect(model.pending.mode == 2)
        #expect(model.apply["mode"] == .sending)
        fake.silent = [Self.pairAt + " state"]             // the pair stops answering its probes, nothing else
        for _ in 1...2 { await model.refresh() }        // the second miss hands the lead to the kitchen
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.pending.mode == nil)
        #expect(model.apply["mode"] == nil)
        #expect(model.activeModeID == 3)

        // The pair reports mode 2 back half a second after the write.
        await Self.wait { fake.requests.filter { $0 == readBack }.count > reads }
        await Self.wait(1) { model.apply["mode"] != nil || model.activeModeID != 3 }
        #expect(model.apply["mode"] == nil)
        #expect(model.activeModeID == 3)
    }

    /// The pair stops answering while its volume is written: the kitchen's controls show neither that volume nor its
    /// badge, also when the write ends.
    @Test func aWriteToTheOldLeadIsNotShownForTheNewOne() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        for _ in 1...3 { await model.refresh() }
        fake.silent = [Self.pairAt]                         // the write fails at once, but the model has not run yet
        model.setVolume(55)
        #expect(model.pending.volume == 55)
        await Self.wait { model.pending.volume == nil }
        #expect(model.apply["volume"] == .failed("no answer"))
        for _ in 1...2 { await model.refresh() }        // the second miss hands the lead to the kitchen
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.apply["volume"] == nil)

        fake.silent = []
        for _ in 1...4 { await model.refresh() }
        #expect(model.lead?.base == Self.pairAt)
        model.setVolume(55)                                 // read back half a second later, as 30: not confirmed yet
        await Self.wait { fake.writes.count > 1 }
        fake.silent = [Self.pairAt]
        for _ in 1...2 { await model.refresh() }
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.pending.volume == nil)
        #expect(model.apply["volume"] == nil)
    }

    /// The same, with the pair's confirmation landing during the pass that hands the lead over, while the
    /// pair still leads: the kitchen's modes are read all the same, and the badge goes with the pair's chips.
    @Test func aConfirmationDuringTheLeadChangeDoesNotHideTheNewLeadsMode() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen", active: 3)
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        for _ in 1...3 { await model.refresh() }

        model.activateMode(2)
        fake.silent = [Self.pairAt + " state"]
        await model.refresh()                               // the first miss: the pair keeps the lead
        fake.delay(Self.kitchen, "speakerlink/association", 1.5)
        let pass = Task { await model.refresh() }           // the second, and the confirmation lands meanwhile
        await Self.wait { Self.applied(model.apply["mode"]) }
        #expect(model.activeModeID == 2)
        await pass.value
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.activeModeID == 3)
        #expect(model.apply["mode"] == nil)
    }

    /// The kitchen leads and takes a mode, then stops answering while nothing else answers, so the pair, a
    /// primary, leads again with no topology read. The write still ends when the kitchen reports the mode back:
    /// its result is not shown, its pending chip and its sending badge go, and a badge set since stays.
    @Test(arguments: [false, true]) func aModeWriteThatEndsAfterTheLeadMovedIsOver(_ clickedSince: Bool) async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen", active: 3)
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        for _ in 1...2 { await model.refresh() }
        fake.silent = [Self.pairAt]
        for _ in 3...5 { await model.refresh() }            // the pair misses twice: the kitchen leads
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.activeModeID == 3)

        model.activateMode(2)
        fake.delay(Self.kitchen, "sound/listening-modes/active", 1)
        fake.silent = [Self.pairAt, Self.kitchen + " state"]
        for _ in 6...7 { await model.refresh() }            // the kitchen misses twice, and nothing answers
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.pending.mode == 2)
        #expect(model.apply["mode"] == .sending)
        if clickedSince {
            model.activateMode(1)
            #expect(model.apply["mode"] == .failed("no speaker is reachable"))
        }
        // The kitchen reports mode 2 back one and a half seconds after the write.
        await Self.wait(4) { model.pending.mode == nil }
        let badge: ApplyState? = clickedSince ? .failed("no speaker is reachable") : nil
        #expect(model.pending.mode == nil)
        #expect(model.apply["mode"] == badge)
        #expect(model.activeModeID == 3)
    }

    /// The kitchen leads, and the pair comes up with its association silent at first. Until that is read the
    /// primary is a standalone speaker and the kitchen leads, so the next pass reads it again.
    @Test func aPairWhoseAssociationIsSilentAtFirstLeadsOnTheNextPass() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        await model.refresh()
        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        fake.silent = [Self.pairAt + " speakerlink/association"]
        await model.refresh()
        #expect(model.lead?.base == Self.kitchen)
        #expect(model.pairName == nil)
        fake.silent = []
        await model.refresh()
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.pairName == "Living Room")
    }

    /// A speaker whose association never answers, as on a product without the pairing API, is read again on the
    /// next pass once, then on the schedule only. A pair that comes up meanwhile with its association silent is
    /// still read again on the next pass.
    @Test func aSilentAssociationIsReadAgainOnceInARow() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.silent = [Self.kitchen + " speakerlink/association"]
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        for _ in 1...9 { await model.refresh() }
        // Pass 1 reads it, pass 2 again, and then the schedule: passes 5 and 9.
        #expect(fake.requests(to: Self.kitchen).filter { $0.hasSuffix(" speakerlink/association") }.count == 4)

        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        fake.silent.insert(Self.pairAt + " speakerlink/association")
        await model.refresh()                               // pass 10 reads it, as the pair came up
        #expect(model.lead?.base == Self.kitchen)
        fake.silent.remove(Self.pairAt + " speakerlink/association")
        await model.refresh()                               // pass 11 reads it again
        #expect(model.lead?.base == Self.pairAt)
    }

    /// An association that was silent, then answered, is read again on the next pass when it is silent once
    /// more: here a single speaker that has been paired since, which leads once it is read.
    @Test func anAssociationSilentOnceMoreIsReadAgainOnTheNextPass() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.single(Self.pairAt, "Study")
        fake.silent = [Self.pairAt + " speakerlink/association"]
        let (model, _, _) = Self.model(fake, saved: [Self.kitchen, Self.pairAt])
        await model.refresh()                               // pass 1 reads it: silent
        fake.silent = []
        for _ in 2...4 { await model.refresh() }            // pass 2 reads it again: a single speaker
        #expect(model.lead?.base == Self.kitchen)

        fake.pair(Self.pairAt, "Living Room", secondary: "12345678")
        fake.silent = [Self.pairAt + " speakerlink/association"]
        await model.refresh()                               // pass 5 reads it on the schedule: silent again
        #expect(model.lead?.base == Self.kitchen)
        fake.silent = []
        await model.refresh()                               // pass 6 reads it again
        #expect(model.lead?.base == Self.pairAt)
        #expect(model.pairName == "Living Room")
    }

    // — serial numbers ————————————————————————————————————————————————

    /// A speaker added by its address has no serial number recorded. It is asked once, when it answers.
    @Test func aSavedSpeakerWithoutASerialNumberIsAskedForIt() async {
        let fake = Speakers()
        fake.single(Self.primary, "Kitchen")
        fake.serialNumber(Self.primary, "12345678")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary])
        await model.refresh()
        await Self.wait { settings.serials[Self.primary] != nil }
        #expect(settings.serials[Self.primary] == "12345678")
        for _ in 1...2 { await model.refresh() }
        #expect(fake.serialRequests == [Self.primary])
    }

    /// A speaker that gives no serial number is asked once, not on every pass.
    @Test func aSpeakerThatGivesNoSerialNumberIsAskedOnce() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        let (model, settings, _) = Self.model(fake, saved: [Self.kitchen])
        for _ in 1...4 { await model.refresh() }
        await Self.wait(1) { fake.serialRequests.count > 1 }
        #expect(fake.serialRequests == [Self.kitchen])
        #expect(settings.serials[Self.kitchen] == nil)
    }

    /// Forget while the request for the serial number is out: its answer records nothing.
    @Test func anAddressForgottenWhileItIsAskedRecordsNothing() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.serialNumber(Self.kitchen, "12345678")
        fake.delay(Self.kitchen, "serial number", 1.5)
        let (model, settings, _) = Self.model(fake, saved: [Self.kitchen])
        await model.refresh()
        await Self.wait { fake.serialRequests == [Self.kitchen] }
        settings.forget(Self.kitchen)
        await Self.wait(5) { fake.serialsAnswered == 1 }
        await Self.wait(1) { settings.serials[Self.kitchen] != nil }
        #expect(settings.serials[Self.kitchen] == nil)
    }

    /// Forget, then Add by its address before a pass has seen it gone: Forget erased the serial number, so the
    /// speaker is asked for it again.
    @Test func aSpeakerForgottenAndAddedAgainIsAskedAgain() async {
        let fake = Speakers()
        fake.single(Self.kitchen, "Kitchen")
        fake.serialNumber(Self.kitchen, "12345678")
        let (model, settings, _) = Self.model(fake, saved: [Self.kitchen])
        await model.refresh()
        await Self.wait { settings.serials[Self.kitchen] != nil }
        settings.forget(Self.kitchen)
        #expect(model.add(Self.kitchen))
        #expect(!model.add(Self.kitchen))                   // in use already
        await model.refresh()
        await Self.wait { settings.serials[Self.kitchen] != nil }
        #expect(settings.serials[Self.kitchen] == "12345678")
        #expect(fake.serialRequests == [Self.kitchen, Self.kitchen])
    }

    /// The secondary's old address was asked for its serial number before the pair was set up, and is set aside.
    /// Then the router gives it to another speaker, and the user adds it by its address: it is used again, the
    /// secondary's serial number is cleared, and the speaker that answers there is asked for its own.
    @Test func addingASetAsideAddressAsksTheSpeakerThereForItsSerialNumber() async {
        let fake = Speakers()
        fake.single(Self.primary, "Beolab 8 Left")
        fake.single(Self.old, "Beolab 8 Right")
        fake.serialNumber(Self.old, "12345678")
        let (model, settings, _) = Self.model(fake, saved: [Self.primary, Self.old], serials: [Self.primary: "87654321"])
        await model.refresh()
        await Self.wait { settings.serials[Self.old] != nil }
        fake.silent = [Self.old]                            // paired: the secondary leaves the Wi-Fi
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        for _ in 2...5 { await model.refresh() }            // pass 5 reads the pair
        #expect(settings.setAside == [Self.old: Self.primary])
        #expect(!Self.bases(model.speakers).contains(Self.old))

        fake.silent = []
        fake.single(Self.old, "Kitchen")
        fake.serialNumber(Self.old, "11111111")
        #expect(model.add(Self.old))
        #expect(settings.setAside.isEmpty)
        #expect(settings.serials[Self.old] == nil)
        #expect(settings.speakers == [Self.primary, Self.old])
        await model.refresh()
        await Self.wait { settings.serials[Self.old] != nil }
        #expect(settings.serials[Self.old] == "11111111")
        #expect(fake.serialRequests == [Self.old, Self.old])
        #expect(Self.bases(model.others) == [Self.old])
    }
}
