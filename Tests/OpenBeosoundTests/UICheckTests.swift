import Testing
@testable import OpenBeosound

/// The UI check's first steps on the speakers (UICheck.checkSpeakers): a first launch that finds several speakers saves
/// none, and that is no failure.
@Suite struct UICheckTests {
    static func found(_ ip: String, api: String = "ok") -> Found {
        Found(ip: ip, name: "Beolab 8", jid: "", serial: "", model: "Beolab 8", mac: "", api: api)
    }

    @Test func aFirstLaunchScanPassesWhenItFinished() {
        let one = UICheck.firstLaunchScan(phase: .finished, found: [Self.found("192.168.1.20")], added: ["192.168.1.20"])
        #expect(one.ok && one.unsaved == nil)
        #expect(one.detail == "found 192.168.1.20; saved 192.168.1.20")
        // Several speakers: none is saved, so none can come online.
        let two = UICheck.firstLaunchScan(phase: .finished, found: [Self.found("192.168.1.20"), Self.found("192.168.1.30")], added: [])
        #expect(two.ok)
        #expect(two.detail == "found 192.168.1.20, 192.168.1.30; saved nothing, because it found 2 speakers")
        #expect(two.unsaved == "the first-launch scan saved nothing, because it found 2 speakers")
        // One speaker, or devices whose API does not answer: "speakers online" is not skipped.
        #expect(UICheck.firstLaunchScan(phase: .finished, found: [Self.found("192.168.1.20")], added: []).unsaved == nil)
        let silent = UICheck.firstLaunchScan(phase: .finished, found: [Self.found("192.168.1.21", api: "silent")], added: [])
        #expect(silent.ok && silent.unsaved == nil)
        #expect(silent.detail == "found 192.168.1.21 (API not answering); saved nothing")
        let silentTwo = [Self.found("192.168.1.21", api: "silent"), Self.found("192.168.1.22", api: "silent")]
        #expect(UICheck.firstLaunchScan(phase: .finished, found: silentTwo, added: []).unsaved == nil)
        #expect(UICheck.firstLaunchScan(phase: .finished, found: [], added: []).detail == "found no speaker; saved nothing")
    }

    @Test func aFirstLaunchScanThatDidNotFinishFails() {
        #expect(!UICheck.firstLaunchScan(phase: .failed("no network"), found: [], added: []).ok)
        #expect(!UICheck.firstLaunchScan(phase: .stopped, found: [Self.found("192.168.1.20")], added: []).ok)
        #expect(!UICheck.firstLaunchScan(phase: .idle, found: [], added: []).ok)
    }

    /// What a run notes, and whether "speakers online" waited for the speakers to answer.
    @MainActor static func steps(_ launch: UICheck.LaunchScan?, saved: [String] = []) async -> (notes: [String], waited: Bool) {
        var notes: [String] = [], waited = false
        await UICheck.checkSpeakers(launch, saved: saved, record: { notes.append("\($0) \($1 ? "ok" : "FAIL"): \($2)") }) {
            waited = true
            return (false, "Beolab 8 [192.168.1.20] OFFLINE")
        }
        return (notes, waited)
    }

    @Test @MainActor func severalSpeakersSkipSpeakersOnline() async {
        let two = await Self.steps((.finished, "192.168.1.0/24", [Self.found("192.168.1.20"), Self.found("192.168.1.30")], []))
        #expect(two.notes == ["first-launch scan ok: 192.168.1.0/24: found 192.168.1.20, 192.168.1.30; saved nothing, because it found 2 speakers",
                              "speakers online ok: skipped: the first-launch scan saved nothing, because it found 2 speakers"])
        #expect(!two.waited)
        // One speaker saved: "speakers online" waits for it to answer.
        let one = await Self.steps((.finished, "192.168.1.0/24", [Self.found("192.168.1.20")], ["192.168.1.20"]))
        #expect(one.notes == ["first-launch scan ok: 192.168.1.0/24: found 192.168.1.20; saved 192.168.1.20",
                              "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
        #expect(one.waited)
        // A sweep that did not finish fails, and "speakers online" still waits.
        let stopped = await Self.steps((.stopped, "", [], []))
        #expect(stopped.notes == ["first-launch scan FAIL: did not finish (stopped)", "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
        // Speakers saved before the launch.
        let before = await Self.steps(nil, saved: ["192.168.1.20", "192.168.1.30"])
        #expect(before.notes == ["saved speakers ok: 192.168.1.20, 192.168.1.30", "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
    }
}
