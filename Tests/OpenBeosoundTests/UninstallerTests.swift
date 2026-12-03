import Foundation
import ServiceManagement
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

        let status = try runHelper(trash: trash, home: home, items)
        #expect(status == 0)
        for folder in data { #expect(!fm.fileExists(atPath: folder.path), "still there: \(folder.lastPathComponent)") }
        #expect(!fm.fileExists(atPath: app.path))
        let trashed = try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".Trash").path)
        #expect(trashed == (trash ? ["OpenBeosound.app"] : []))
    }

    /// When the app or its folder cannot be written to, the sheet says the app stays. The helper must then
    /// not get it: with "Delete it permanently" chosen earlier, `rm -rf` would empty the bundle but leave it.
    @Test(arguments: [false, true]) func aBlockedAppIsNeverHandedToTheHelper(_ lockFolder: Bool) throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("obs-uninstall-\(UUID().uuidString)")
        let app = home.appendingPathComponent("Applications/OpenBeosound.app")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let log = home.appendingPathComponent("Library/Logs/OpenBeosound.log")
        for file in [plist, log] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let locked = lockFolder ? app.deletingLastPathComponent() : app
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: home)
        }
        let items = [RemovalItem(id: "log", title: "", detail: "", path: log, when: .onQuit),
                     RemovalItem(id: "bundle", title: "", detail: "", path: app, when: .onQuit)]

        #expect(Uninstaller.blocked(items))
        #expect(Uninstaller.helperArguments(items) == ["", log.path])
        let status = try runHelper(trash: false, home: home, items)
        #expect(status == 0)
        #expect(!fm.fileExists(atPath: log.path))
        #expect(fm.fileExists(atPath: plist.path))
    }

    /// An app moved or put in the Trash while it runs is not blocked, whatever its old folder allows: the sheet
    /// must not say it is not writable.
    @Test(arguments: [false, true]) func anAppThatIsGoneIsNotBlocked(_ lockFolder: Bool) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("obs-uninstall-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if lockFolder { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? fm.removeItem(at: folder)
        }
        let gone = folder.appendingPathComponent("OpenBeosound.app")
        #expect(!Uninstaller.blocked([RemovalItem(id: "bundle", title: "", detail: "", path: gone, when: .onQuit)]))
    }

    /// When the app stays where it is, it is listed apart from what goes, and the counts and the total that
    /// the sheet and the log show leave it out. What goes when the user clicks Quit and finish is counted from
    /// the rows on the disk. Whether the app can be written to is read with the list, so the sheet goes by what
    /// the last scan found.
    @Test func anAppThatStaysIsNotCountedWithWhatGoes() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("obs-uninstall-\(UUID().uuidString)")
        let app = home.appendingPathComponent("Applications/OpenBeosound.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
            try? fm.removeItem(at: home)
        }
        func row(_ id: String, _ when: RemovalItem.When, bytes: Int64, at path: URL? = nil) -> RemovalItem {
            RemovalItem(id: id, title: "", detail: "", path: path ?? home.appendingPathComponent(id), when: when,
                        bytes: bytes, exists: bytes > 0)
        }
        let rows = [row("support", .now, bytes: 100), row("log", .onQuit, bytes: 20), row("cookies", .onQuit, bytes: 0),
                    row("bundle", .onQuit, bytes: 5000, at: app)]
        let writable = Uninstaller(items: rows)
        #expect(!writable.appStays)
        #expect(writable.stayingItems.isEmpty)
        #expect(writable.onQuitItems.map(\.id) == ["log", "cookies", "bundle"])
        #expect(writable.goingItems.count == 4)
        #expect(writable.foundCount == 3)
        #expect(writable.totalBytes == 5120)
        #expect(writable.onQuitCount == 2)
        #expect(writable.onQuitText == "2 items go")

        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.path)
        #expect(!writable.appStays)
        let locked = Uninstaller(items: rows)
        #expect(locked.bundleBlocked)
        #expect(!locked.bundleGone)
        #expect(locked.appStays)
        #expect(locked.stayingItems.map(\.id) == ["bundle"])
        #expect(locked.liveItems.map(\.id) == ["support"])
        #expect(locked.onQuitItems.map(\.id) == ["log", "cookies"])
        #expect(locked.goingItems.count == 3)
        #expect(locked.foundCount == 2)
        #expect(locked.totalBytes == 120)
        #expect(locked.onQuitCount == 1)
        #expect(locked.onQuitText == "1 item goes")
    }

    /// An app that is no longer where it was opened from stays wherever it is now. Like an app the list has no
    /// row for, it is listed neither with what goes nor with what stays, and the helper does not get its path.
    @Test func anAppThatIsGoneIsLeftOutOfTheRemoval() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("obs-uninstall-\(UUID().uuidString)")
        let log = RemovalItem(id: "log", title: "", detail: "", path: home.appendingPathComponent("OpenBeosound.log"),
                              when: .onQuit, bytes: 20, exists: true)
        let gone = RemovalItem(id: "bundle", title: "", detail: "",
                               path: home.appendingPathComponent("Applications/OpenBeosound.app"), when: .onQuit)
        let uninstaller = Uninstaller(items: [log, gone])
        #expect(uninstaller.bundleGone)
        #expect(!uninstaller.bundleBlocked)
        #expect(uninstaller.appStays)
        #expect(uninstaller.stayingItems.isEmpty)
        #expect(uninstaller.goingItems.map(\.id) == ["log"])
        #expect(uninstaller.onQuitItems.map(\.id) == ["log"])
        #expect(uninstaller.foundCount == 1)
        #expect(uninstaller.totalBytes == 20)
        #expect(Uninstaller.helperArguments(uninstaller.onQuitItems) == ["", home.appendingPathComponent("OpenBeosound.log").path])

        #expect(Uninstaller(items: [log]).appStays)
        #expect(!Uninstaller().appStays)
    }

    /// Runs the helper for real with `home` as its home folder and returns its exit status. A process that
    /// has already exited stands in for the app the helper waits for.
    private func runHelper(trash: Bool, home: URL, _ items: [RemovalItem]) throws -> Int32 {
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
        return helper.terminationStatus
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

    /// A login item that waits for the user's approval is registered, so the removal unregisters it and then
    /// checks that it is gone.
    @Test func aLoginItemWaitingForApprovalIsRegistered() {
        #expect(Settings.loginItemRegistered(.enabled))
        #expect(Settings.loginItemRegistered(.requiresApproval))
        #expect(!Settings.loginItemRegistered(.notRegistered))
        #expect(!Settings.loginItemRegistered(.notFound))
    }
}
