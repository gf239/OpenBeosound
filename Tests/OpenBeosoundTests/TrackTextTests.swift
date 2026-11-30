import Testing
@testable import OpenBeosound

/// A Bluetooth source with no track information sends the words "Not Provided" where a title belongs.
@Suite struct TrackTextTests {
    @Test func aPlaceholderIsNoTitle() {
        #expect(PairModel.told("Not Provided") == "")
        #expect(PairModel.told(" not provided ") == "")
        #expect(PairModel.told(nil) == "")
        #expect(PairModel.told(42) == "")
    }

    @Test func aRealTitleIsKept() {
        #expect(PairModel.told("Some Title") == "Some Title")
        #expect(PairModel.told("  Not Provided Yet ") == "Not Provided Yet")
    }
}
