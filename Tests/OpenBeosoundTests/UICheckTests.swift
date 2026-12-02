import Testing
@testable import OpenBeosound

/// The UI check's first steps on the speakers (UICheck.checkSpeakers), and its picture of the popover. A first launch
/// that finds several speakers saves none, and that is no failure; a picture of the popover without a speaker is.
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

    /// A launch sweep that has ended, as the check reads it.
    struct Sweep: UICheck.LaunchScan {
        let phase: ScanModel.Phase, cidr: String, found: [Found], added: [String]
        var isRunning: Bool { phase == .sweeping || phase == .identifying }
        init(_ phase: ScanModel.Phase, _ cidr: String = "", _ found: [Found] = [], _ added: [String] = []) {
            (self.phase, self.cidr, self.found, self.added) = (phase, cidr, found, added)
        }
    }

    /// What a run notes, and whether "speakers online" waited for the speakers to answer.
    @MainActor static func steps(_ scan: some UICheck.LaunchScan, saved: [String] = [],
                                 online: (ok: Bool, detail: String) = (false, "Beolab 8 [192.168.1.20] OFFLINE")) async -> (notes: [String], waited: Bool) {
        var notes: [String] = [], waited = false
        await UICheck.checkSpeakers(scan, saved: saved, record: { notes.append("\($0) \($1 ? "ok" : "FAIL"): \($2)") }) {
            waited = true
            return online
        }
        return (notes, waited)
    }

    @Test @MainActor func severalSpeakersSkipSpeakersOnline() async {
        let two = await Self.steps(Sweep(.finished, "192.168.1.0/24", [Self.found("192.168.1.20"), Self.found("192.168.1.30")]))
        #expect(two.notes == ["first-launch scan ok: 192.168.1.0/24: found 192.168.1.20, 192.168.1.30; saved nothing, because it found 2 speakers",
                              "speakers online ok: skipped: the first-launch scan saved nothing, because it found 2 speakers"])
        #expect(!two.waited)
        // One speaker saved: "speakers online" waits for it to answer.
        let one = await Self.steps(Sweep(.finished, "192.168.1.0/24", [Self.found("192.168.1.20")], ["192.168.1.20"]), saved: ["192.168.1.20"])
        #expect(one.notes == ["first-launch scan ok: 192.168.1.0/24: found 192.168.1.20; saved 192.168.1.20",
                              "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
        #expect(one.waited)
        // A sweep that did not finish fails, and "speakers online" still waits.
        let stopped = await Self.steps(Sweep(.stopped))
        #expect(stopped.notes == ["first-launch scan FAIL: did not finish (stopped)", "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
        // Speakers saved before the launch: the app did not sweep, so the check waits for none.
        let clock = ContinuousClock(), started = clock.now
        let before = await Self.steps(ScanModel(), saved: ["192.168.1.20", "192.168.1.30"])
        #expect(before.notes == ["saved speakers ok: 192.168.1.20, 192.168.1.30", "speakers online FAIL: Beolab 8 [192.168.1.20] OFFLINE"])
        #expect(clock.now - started < .seconds(5))
    }

    /// With a speaker forgotten and none saved, the app does not sweep at launch: the check waits for no sweep and says why.
    @Test @MainActor func nothingSavedAndNoSweepFails() async {
        let clock = ContinuousClock(), started = clock.now
        let none = await Self.steps(ScanModel(), online: UICheck.speakersOnline([]))
        #expect(none.notes == ["saved speakers FAIL: none; a speaker was forgotten, so the app does not scan at launch | add yours in Settings › Speakers, or run with --fresh",
                               "speakers online FAIL: no speaker saved"])
        #expect(clock.now - started < .seconds(5))
    }

    /// A launch sweep that ended before the check looked, for example one that failed at once without a network.
    @Test @MainActor func aLaunchSweepThatEndedEarlyIsReported() async {
        let failed = await Self.steps(Sweep(.failed("no network")))
        #expect(failed.notes.first == "first-launch scan FAIL: did not finish (failed(\"no network\"))")
    }

    @Test func speakersOnlineNamesEachSpeaker() {
        let none = UICheck.speakersOnline([])
        #expect(!none.ok)
        #expect(none.detail == "no speaker saved")
        let left = PairModel.Speaker(base: "192.168.1.20", name: "Beolab 8 Left", online: true, status: "PLAYING")
        #expect(UICheck.speakersOnline([left]).ok)
        let two = UICheck.speakersOnline([left, PairModel.Speaker(base: "192.168.1.30", status: "OFFLINE")])
        #expect(!two.ok)
        #expect(two.detail == "Beolab 8 Left [192.168.1.20] online; 192.168.1.30 [192.168.1.30] OFFLINE")
    }

    /// What the popover's picture step notes, and whether it saved the picture.
    @MainActor static func picture(_ speakers: [PairModel.Speaker]) -> (notes: [String], saved: Bool) {
        var notes: [String] = [], saved = false
        UICheck.popoverPicture(speakers, "light", record: { notes.append("\($0) \($1 ? "ok" : "FAIL"): \($2)") }) { saved = true }
        return (notes, saved)
    }

    /// The popover's picture goes into the README only with a speaker in it, each shown by its name.
    @Test @MainActor func aPopoverPictureNeedsASpeakerShownByName() {
        let none = Self.picture([])
        #expect(none.notes == ["popover picture shows a speaker (light) FAIL: no speaker saved in the app | add yours in Settings › Speakers, then take the pictures again without --fresh"])
        #expect(!none.saved)
        let left = PairModel.Speaker(base: "192.168.1.20", name: "Beolab 8 Left")
        let named = Self.picture([left])
        #expect(named.notes == ["popover picture shows no address (light) ok: every speaker is shown by its name"])
        #expect(named.saved)
        let bare = Self.picture([left, PairModel.Speaker(base: "192.168.1.30", name: "192.168.1.30")])
        #expect(bare.notes == ["popover picture shows no address (light) FAIL: 1 speaker(s) shown by address | take the pictures again"])
        #expect(!bare.saved)
    }
}
