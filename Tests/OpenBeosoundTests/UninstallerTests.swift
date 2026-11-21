import Testing
@testable import OpenBeosound

@Suite @MainActor struct UninstallerTests {
    @Test func onlyTheAppGoesToTheTrash() {
        let script = Uninstaller.helperScript(trash: true)
        #expect(script.contains("*.app)"))
        #expect(script.contains(#"/bin/mv "$f" "$dest""#))
        #expect(script.contains(#"*) /bin/rm -rf "$f" ;;"#))
    }

    @Test func pathsAreArgumentsNeverScript() {
        // Every path reaches the helper as "$@"; none is interpolated into the script text.
        let script = Uninstaller.helperScript(trash: false)
        #expect(script.contains(#"for f in "$@"; do"#))
        #expect(!script.contains("Library/"))
    }
}
