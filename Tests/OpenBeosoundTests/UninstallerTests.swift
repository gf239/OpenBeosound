import Foundation
import Testing
@testable import OpenBeosound

@Suite @MainActor struct UninstallerTests {
    /// Runs the helper for real in a throwaway home folder. The data folders here end in ".app" like
    /// the bundle does; only the bundle may reach the Trash.
    @Test(arguments: [true, false]) func onlyTheAppGoesToTheTrash(_ trash: Bool) throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("obs-uninstall-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        let app = home.appendingPathComponent("Applications/OpenBeosound.app")
        let data = ["Library/WebKit/com.openbeosound.app", "Library/Caches/com.openbeosound.app",
                    "Library/HTTPStorages/com.openbeosound.app", "Library/Logs/Open Beosound's.log"]
            .map { home.appendingPathComponent($0) }
        for folder in [app, home.appendingPathComponent(".Trash")] + data {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let items = data.enumerated().map { RemovalItem(id: "d\($0.offset)", title: "", detail: "", path: $0.element, when: .onQuit) }
            + [RemovalItem(id: "bundle", title: "", detail: "", path: app, when: .onQuit)]

        // A process that has already exited stands in for the app the helper waits for.
        let done = Process()
        done.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try done.run()
        done.waitUntilExit()

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.environment = ["HOME": home.path]
        helper.arguments = ["-c", Uninstaller.helperScript(trash: trash, waitFor: done.processIdentifier), "test"]
            + Uninstaller.helperArguments(items)
        try helper.run()
        helper.waitUntilExit()

        #expect(helper.terminationStatus == 0)
        for folder in data { #expect(!fm.fileExists(atPath: folder.path), "still there: \(folder.lastPathComponent)") }
        #expect(!fm.fileExists(atPath: app.path))
        let trashed = try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".Trash").path)
        #expect(trashed == (trash ? ["OpenBeosound.app"] : []))
    }

    @Test func withoutABundleNothingIsTrashed() {
        let args = Uninstaller.helperArguments([RemovalItem(id: "log", title: "", detail: "", path: URL(fileURLWithPath: "/tmp/x.log"), when: .onQuit)])
        #expect(args == ["", "/tmp/x.log"])
    }

    @Test func sizesAreWrittenInEnglishWithADecimalPoint() {
        #expect(Uninstaller.size(0) == "0 bytes")
        #expect(Uninstaller.size(500) == "500 bytes")
        #expect(Uninstaller.size(721_000) == "721 kB")
        #expect(Uninstaller.size(10_800_000) == "10.8 MB")
    }

    @Test func pathsAreArgumentsNeverScript() {
        // Every path reaches the helper as "$@"; none is interpolated into the script text.
        let script = Uninstaller.helperScript(trash: false)
        #expect(script.contains(#"for f in "$@"; do /bin/rm -rf "$f"; done"#))
        #expect(!script.contains("Library/"))
    }

    @Test func removesOnlyItsOwnFiles() {
        // Every path is in ~/Library and named for the app. A path without the name, for example
        // ~/Library/WebKit, would take the files of every app with it.
        let id = Bundle.main.bundleIdentifier ?? "com.openbeosound.app"
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path + "/"
        for item in RemovalPlan.candidates() {
            guard let path = item.path else { continue }
            let name = path.lastPathComponent
            #expect(path.path.hasPrefix(library), "\(item.id)")
            #expect([id, "OpenBeosound"].contains { name == $0 || name.hasPrefix($0 + ".") }, "\(item.id): \(name)")
        }
    }
}
