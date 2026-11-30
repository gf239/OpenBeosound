import Testing
@testable import OpenBeosound

@Suite struct SpeakerAddressTests {
    @Test(arguments: ["192.168.1.20", "10.0.0.5", "172.16.4.9", "172.31.255.1", "169.254.10.10",
                      "192.168.1.20/proxy/12345678", "10.1.2.3/proxy/AB-12_x"])
    func acceptsSpeakerAddresses(_ base: String) {
        #expect(SpeakerAPI.validate(base: base))
    }

    @Test(arguments: ["127.0.0.1", "0.0.0.0", "8.8.8.8", "172.32.0.1", "100.64.0.1", "192.169.0.1",
                      "localhost", "example.com", "192.168.1", "192.168.1.256", "192.168.01.2", "+1.2.3.4",
                      "+10.0.0.1", "10.-0.0.1",
                      "192.168.1.20/proxy/", "192.168.1.20/proxy/a b", "192.168.1.20/other/1", "192.168.1.20/proxy/../x", ""])
    func refusesEverythingElse(_ base: String) {
        #expect(!SpeakerAPI.validate(base: base))
    }

    @Test func buildsAPIURLs() {
        #expect(SpeakerAPI.url(base: "192.168.1.20", path: "sound/volume")?.absoluteString
                == "http://192.168.1.20/api/v1/sound/volume")
        #expect(SpeakerAPI.url(base: "192.168.1.20", path: "/playback/seek?position_ms=10")?.absoluteString
                == "http://192.168.1.20/api/v1/playback/seek?position_ms=10")
    }

    @Test(arguments: ["../admin", "sound/../../x", "./state", "a/%2e%2e/b", "a%2Fb", "a\\b", "a%5cb"])
    func refusesPathsThatLeaveTheAPI(_ path: String) {
        #expect(SpeakerAPI.url(base: "192.168.1.20", path: path) == nil)
    }

    @Test(arguments: ["8.8.8.0/24", "1.1.1.1/32", "192.167.255.0/23", "172.32.0.0/24", "127.0.0.0/24"])
    func scanRefusesPublicRanges(_ cidr: String) async {
        await #expect {
            try await Scanner.scan(cidr: cidr) { _ in Issue.record("a sweep of \(cidr) started") }
        } throws: { error in
            if case Scanner.Failure.notPrivate = error { return true }
            return false
        }
    }

    @Test func scanRefusesRangesLargerThanASlash20() async {
        await #expect {
            try await Scanner.scan(cidr: "10.0.0.0/19") { _ in Issue.record("a sweep of 10.0.0.0/19 started") }
        } throws: { error in
            if case Scanner.Failure.tooLarge = error { return true }
            return false
        }
    }
}
