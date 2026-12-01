import Foundation
import Testing
@testable import OpenBeosound

/// What ScanModel saves for the speakers a sweep finds, with the settings kept in memory. The events are sent
/// here: no sweep runs, and no request leaves the process.
@MainActor @Suite struct ScanModelTests {
    static let primary = "192.168.1.20", old = "192.168.1.21", kitchen = "192.168.1.11", moved = "192.168.1.23"

    static func found(_ ip: String, serial: String, api: String = "ok") -> Found {
        Found(ip: ip, name: "Beolab 8", jid: "", serial: serial, model: "Beolab 8", mac: "", api: api)
    }

    /// Saved: a pair's primary, the address its secondary had on the Wi-Fi, set aside, and the kitchen.
    static func settings() -> Settings {
        let settings = Settings(store: PairModelTests.Memory())
        settings.speakers = [primary, old, kitchen]
        settings.serials = [primary: "87654321", old: "12345678", kitchen: "11111111"]
        settings.setAside = [old: primary]
        return settings
    }

    static func scan(_ settings: Settings, _ lines: PairModelTests.Lines = .init()) -> ScanModel {
        ScanModel(settings: settings, log: { text, _ in lines.all.append(text) })
    }

    /// The kitchen's lease changes, and the router gives it the address the secondary had. A scan finds it
    /// there and moves it, as the saved entry there is stale.
    @Test func aScanMovesASpeakerToASetAsideAddress() {
        let settings = Self.settings()
        let lines = PairModelTests.Lines()
        let scan = Self.scan(settings, lines)
        scan.apply(.found(Self.found(Self.old, serial: "11111111"), secs: 1), from: 0)
        #expect(settings.speakers == [Self.primary, Self.old])
        #expect(settings.serials == [Self.primary: "87654321", Self.old: "11111111"])
        #expect(settings.setAside.isEmpty)
        #expect(settings.speakersInUse == [Self.primary, Self.old])
        #expect(scan.added == [Self.old])
        #expect(lines.count("moved to \(Self.old) (was \(Self.kitchen))") == 1)
    }

    /// Another speaker answers at that address: the address is no longer saved, so its row offers Add.
    @Test func aSpeakerThatIsNotSavedAtASetAsideAddressCanBeAdded() {
        let settings = Self.settings()
        let scan = Self.scan(settings)
        scan.apply(.found(Self.found(Self.old, serial: "99999999"), secs: 1), from: 0)
        #expect(settings.speakers == [Self.primary, Self.kitchen])
        #expect(settings.serials[Self.old] == nil)
        #expect(settings.setAside.isEmpty)
        #expect(scan.added.isEmpty)
        #expect(settings.add(Self.old, serial: "99999999"))
        #expect(settings.speakersInUse == [Self.primary, Self.kitchen, Self.old])
        #expect(settings.serials[Self.old] == "99999999")
    }

    /// The secondary itself, back on the Wi-Fi at its old address: the address is used again as it was saved.
    @Test func theSecondaryBackAtItsOldAddressIsUsedAgain() {
        let settings = Self.settings()
        let scan = Self.scan(settings)
        scan.apply(.found(Self.found(Self.old, serial: "12345678"), secs: 1), from: 0)
        #expect(settings.speakers == [Self.primary, Self.old, Self.kitchen])
        #expect(settings.serials[Self.old] == "12345678")
        #expect(settings.setAside.isEmpty)
        #expect(scan.added.isEmpty)
    }

    /// A device whose API does not answer at a set-aside address stays set aside, and its row offers Add.
    /// Add uses the address again: the secondary's serial number gives way to the scan's, or is cleared.
    @Test func addOnARowUsesASetAsideAddressAgain() {
        let settings = Self.settings()
        let scan = Self.scan(settings)
        scan.apply(.found(Self.found(Self.old, serial: "", api: "silent"), secs: 1), from: 0)
        #expect(settings.setAside == [Self.old: Self.primary])
        #expect(!settings.speakersInUse.contains(Self.old))
        #expect(settings.add(Self.old))
        #expect(settings.setAside.isEmpty)
        #expect(settings.serials[Self.old] == nil)
        #expect(settings.speakers == [Self.primary, Self.old, Self.kitchen])

        let again = Self.settings()
        #expect(again.add(Self.old, serial: "11111111"))
        #expect(again.setAside.isEmpty)
        #expect(again.serials[Self.old] == "11111111")
    }

    /// The primary's lease changes and a scan moves it: the address its secondary had stays set aside for it
    /// at its new address, so the passes that follow neither release that address nor ask it.
    @Test func aPrimaryMovedByAScanKeepsItsSecondarysOldAddressSetAside() async {
        let fake = PairModelTests.Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, lines) = PairModelTests.model(fake, saved: [Self.primary, Self.old],
                                                            serials: [Self.primary: "87654321", Self.old: "12345678"])
        await model.refresh()
        #expect(settings.setAside == [Self.old: Self.primary])

        fake.silent = [Self.primary]
        fake.pair(Self.moved, "Living Room", secondary: "12345678")
        Self.scan(settings).apply(.found(Self.found(Self.moved, serial: "87654321"), secs: 1), from: 0)
        #expect(settings.speakers == [Self.moved, Self.old])
        #expect(settings.setAside == [Self.old: Self.moved])
        let asked = fake.requests(to: Self.old).count
        for _ in 1...5 { await model.refresh() }
        #expect(fake.requests(to: Self.old).count == asked)
        #expect(settings.setAside == [Self.old: Self.moved])
        #expect(lines.count("no longer set aside") == 0)
        #expect(model.lead?.base == Self.moved)
        #expect(model.pairName == "Living Room")
    }

    /// A scan finds the secondary back on the Wi-Fi at its old address while a pass reads the primary's
    /// association, which still lists it, as just after Unpair. That pass does not set the address aside again:
    /// the next one asks it, and it stays in use while a speaker answers there.
    @Test func anAddressFreedDuringATopologyReadStaysInUse() async {
        let fake = PairModelTests.Speakers()
        fake.pair(Self.primary, "Living Room", secondary: "12345678")
        let (model, settings, _) = PairModelTests.model(fake, saved: [Self.primary, Self.old],
                                                        serials: [Self.primary: "87654321", Self.old: "12345678"])
        for _ in 1...4 { await model.refresh() }
        #expect(settings.setAside == [Self.old: Self.primary])

        fake.single(Self.old, "Beolab 8 Right")
        fake.delay(Self.primary, "speakerlink/association", 1.5)
        let read = "GET \(Self.primary) speakerlink/association"
        let reads = fake.requests.filter { $0 == read }.count
        let pass = Task { await model.refresh() }           // pass 5 reads the topology
        await PairModelTests.wait { fake.requests.filter { $0 == read }.count > reads }
        Self.scan(settings).apply(.found(Self.found(Self.old, serial: "12345678"), secs: 1), from: 0)
        #expect(settings.setAside.isEmpty)
        await pass.value
        #expect(settings.setAside.isEmpty)

        fake.delay(Self.primary, "speakerlink/association", 0)
        let asked = fake.requests(to: Self.old).count
        for _ in 6...9 { await model.refresh() }
        #expect(fake.requests(to: Self.old).count > asked)
        #expect(settings.setAside.isEmpty)
        #expect(PairModelTests.bases(model.others) == [Self.old])
        #expect(model.others.first?.online == true)
    }
}
