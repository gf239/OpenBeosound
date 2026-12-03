import CryptoKit
import Foundation
import Testing
@testable import OpenBeosound

@Suite @MainActor struct UpdaterTests {
    private let feedURL = URL(string: "https://github.com/owner/OpenBeosound/releases/latest/download/appcast.json")!
    private let signature = Data(repeating: 7, count: 64).base64EncodedString()
    /// What a release build carries: a feed and a public key. A test runner's own Info.plist has neither.
    private var updatesOn: UpdateConfig { UpdateConfig(feed: feedURL, publicKey: Data(repeating: 1, count: 32)) }

    private func feed(_ fields: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields)
    }

    @Test func parsesAFeedWithARelativeDownload() throws {
        let info = try Updater.parseFeed(try feed([
            "version": "1.1.0", "build": 120, "notes": "Fixes", "url": "OpenBeosound-1.1.0.zip",
            "signature": signature, "published": "2026-12-01T12:00:00Z", "minimumSystemVersion": "14.0",
        ]), relativeTo: feedURL)
        #expect(info.version == "1.1.0")
        #expect(info.build == 120)
        #expect(info.url.absoluteString == "https://github.com/owner/OpenBeosound/releases/latest/download/OpenBeosound-1.1.0.zip")
        #expect(info.signature.count == 64)
        #expect(info.minimumSystemVersion == "14.0")
    }

    @Test func requiresASignature() {
        #expect(throws: Updater.Failure.self) {
            try Updater.parseFeed(try feed(["version": "1.1.0", "build": 120, "url": "a.zip"]), relativeTo: feedURL)
        }
    }

    @Test func refusesPlainHTTPDownloads() {
        #expect(throws: Updater.Failure.self) {
            try Updater.parseFeed(try feed(["version": "1.1.0", "build": 120, "url": "http://example.com/a.zip",
                                            "signature": signature]), relativeTo: feedURL)
        }
    }

    @Test func refusesNonJSON() {
        #expect(throws: Updater.Failure.self) { try Updater.parseFeed(Data("<html>".utf8), relativeTo: feedURL) }
    }

    @Test func verifiesEd25519Signatures() throws {
        let key = Curve25519.Signing.PrivateKey()
        let archive = Data("pretend this is a zip".utf8)
        let signature = try key.signature(for: archive)
        let publicKey = key.publicKey.rawRepresentation
        #expect(UpdateInstaller.verify(archive, signature: signature, publicKey: publicKey))
        #expect(!UpdateInstaller.verify(archive + Data([0]), signature: signature, publicKey: publicKey))
        #expect(!UpdateInstaller.verify(archive, signature: signature,
                                        publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
        #expect(!UpdateInstaller.verify(archive, signature: signature, publicKey: Data([1, 2, 3])))
    }

    @Test func comparesSystemVersions() {
        #expect(UpdateInstaller.systemSatisfies(nil))
        #expect(UpdateInstaller.systemSatisfies("10.15"))
        #expect(!UpdateInstaller.systemSatisfies("99.0"))
    }

    /// A newer build that needs a newer macOS is not a failed check: the status names the version and the macOS
    /// it needs in the normal text colour, keeps the time of the check and offers nothing to install.
    @Test func saysWhichMacOSANewerBuildNeeds() throws {
        func release(needing minimum: String?) throws -> UpdateInfo {
            var fields: [String: Any] = ["version": "1.1.0", "build": 120, "url": "a.zip", "signature": signature]
            fields["minimumSystemVersion"] = minimum
            return try Updater.parseFeed(try feed(fields), relativeTo: feedURL)
        }
        let tooNew = try release(needing: "99.0")
        let fits = try release(needing: "10.15")
        let noMinimum = try release(needing: nil)
        let now = Date()
        let status = Updater.outcome(of: tooNew, currentBuild: 100, at: now)
        #expect(status == .needsNewerMacOS(version: "1.1.0", minimum: "99.0", checked: now))
        #expect(Updater.outcome(of: fits, currentBuild: 100, at: now) == .available(fits))
        #expect(Updater.outcome(of: noMinimum, currentBuild: 100, at: now) == .available(noMinimum))
        #expect(Updater.outcome(of: tooNew, currentBuild: 120, at: now) == .upToDate(now))

        let updater = Updater(config: updatesOn, status: status)
        #expect(updater.statusText == "OpenBeosound 1.1.0 needs macOS 99.0 or later. Last checked \(TimeText.stamp(now)).")
        #expect(!updater.isFailed)
        #expect(updater.availableVersion == nil)
        #expect(!updater.showsReleasesLink)
    }

    /// Before this run's first check, the Updates pane gives the time of the last successful check of an earlier
    /// run, and says "Not checked yet." only when no check has succeeded.
    @Test func givesTheLastCheckOfAnEarlierRun() {
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Updater.idleText(lastCheck: then, found: nil) == "Last checked \(TimeText.stamp(then)).")
        #expect(Updater.idleText(lastCheck: nil, found: nil) == "Not checked yet.")
    }

    /// After a relaunch, the Updates pane also names the newer release that check found: as available, or as
    /// needing a newer macOS than this Mac runs. It names no release that is no newer than the running build, none
    /// that another feed named, such as a debug build's, and none in a build with updates turned off.
    @Test func namesTheReleaseTheLastCheckFound() {
        let then = Date(timeIntervalSince1970: 1_800_000_000), checked = "Last checked \(TimeText.stamp(then))."
        let fits = FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "14.0", feed: feedURL.absoluteString)
        let tooNew = FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "99.0", feed: feedURL.absoluteString)
        #expect(Updater.idleText(lastCheck: then, found: fits) == "Version 1.1.0 was available. \(checked)")
        #expect(Updater.idleText(lastCheck: then, found: tooNew) == "OpenBeosound 1.1.0 needs macOS 99.0 or later. \(checked)")
        #expect(Updater.found(fits, feed: feedURL, build: 100) == fits)
        #expect(Updater.found(fits, feed: feedURL, build: 120) == nil)
        #expect(Updater.found(fits, feed: feedURL, build: 130) == nil)
        let debugFeed = URL(string: "file:///tmp/appcast.json")!
        let debugFound = FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "14.0",
                                     feed: debugFeed.absoluteString)
        #expect(Updater.found(fits, feed: debugFeed, build: 100) == nil)
        #expect(Updater.found(debugFound, feed: feedURL, build: 100) == nil)
        #expect(Updater.found(debugFound, feed: debugFeed, build: 100) == debugFound)
        #expect(Updater.found(fits, feed: nil, build: 100) == nil)
        #expect(Updater.found(nil, feed: feedURL, build: 100) == nil)
    }

    /// A check keeps the release it found, with its feed, whatever build ran the check, also one that needs a newer
    /// macOS. A build names it only while the release is newer than the build.
    @Test func keepsTheReleaseACheckFound() throws {
        let info = try Updater.parseFeed(try feed(["version": "1.1.0", "build": 120, "url": "a.zip", "signature": signature,
                                                   "minimumSystemVersion": "99.0"]), relativeTo: feedURL)
        let kept = Updater.kept(from: info, feed: feedURL)
        #expect(kept == FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "99.0", feed: feedURL.absoluteString))
        #expect(Updater.found(kept, feed: feedURL, build: 100) == kept)
        #expect(Updater.found(kept, feed: feedURL, build: 130) == nil)
    }

    /// The next launch reads what the app kept: the found release, with or without a minimum macOS, or nothing.
    @Test func theNextLaunchReadsTheFoundRelease() {
        let store = PairModelTests.Memory()
        for found in [FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "99.0", feed: feedURL.absoluteString),
                      FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: nil, feed: feedURL.absoluteString)] {
            Settings(store: store).foundUpdate = found
            #expect(Settings(store: store).foundUpdate == found)
        }
        Settings(store: store).foundUpdate = nil
        #expect(Settings(store: store).foundUpdate == nil)
    }

    /// The menu offers the release this run's check found. Before this run's first check and after a failed check
    /// or install, it offers the kept release this build names, if it fits this Mac. It offers nothing while a
    /// check or an install is under way, nor after a check of this run that found nothing it can install.
    @Test func offersTheFoundReleaseInTheMenu() throws {
        let info = try Updater.parseFeed(try feed(["version": "1.2.0", "build": 130, "url": "a.zip", "signature": signature]),
                                         relativeTo: feedURL)
        let fits = FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "14.0", feed: feedURL.absoluteString)
        let tooNew = FoundUpdate(version: "1.1.0", build: 120, minimumSystemVersion: "99.0", feed: feedURL.absoluteString)
        #expect(Updater.offered(status: .available(info), found: fits) == "1.2.0")
        #expect(Updater.offered(status: .idle, found: fits) == "1.1.0")
        #expect(Updater.offered(status: .failed("offline", releasesPage: false), found: fits) == "1.1.0")
        #expect(Updater.offered(status: .idle, found: tooNew) == nil)
        #expect(Updater.offered(status: .idle, found: nil) == nil)
        let later: [UpdateStatus] = [.checking, .downloading, .installing, .readyToRelaunch, .upToDate(Date()),
                                     .needsNewerMacOS(version: "1.2.0", minimum: "99.0", checked: Date())]
        for status in later { #expect(Updater.offered(status: status, found: fits) == nil, "\(status)") }
    }

    /// The Updates pane links to the releases page whenever its text sends the user there.
    @Test func linksToTheReleasesPageWhenTheStatusSendsTheUserThere() {
        let failures: [Updater.Failure] = [
            .notConfigured, .badFeed("x"), .downloadFailed(404), .badSignature, .systemTooOld("99.0"), .badBundle("x"),
            .notABundle, .translocated, .bundleGone("/Applications/OpenBeosound.app"), .notWritable("/Applications"),
            .bundleNotWritable("/Applications/OpenBeosound.app"), .toolFailed("ditto", 1),
        ]
        for failure in failures {
            let sends = failure.localizedDescription.contains("releases page")
            #expect(failure.sendsToReleasesPage == sends, "\(failure)")
            #expect(Updater(config: updatesOn, status: Updater.failed(failure)).showsReleasesLink == sends, "\(failure)")
        }
        #expect(failures.filter(\.sendsToReleasesPage) == [.notConfigured, .bundleNotWritable("/Applications/OpenBeosound.app")])
        #expect(!Updater(config: updatesOn, status: Updater.failed(URLError(.notConnectedToInternet))).showsReleasesLink)
        #expect(!Updater(config: updatesOn).showsReleasesLink)
        #expect(Updater(config: nil).showsReleasesLink)
    }

    @Test func aTestRunnerIsNotAnAppBundle() {
        // `swift test` runs from a plain binary: the updater and the uninstaller must not treat its folder as the app.
        #expect(throws: Updater.Failure.notABundle) { try UpdateInstaller.installedBundle() }
        #expect(!RemovalPlan.candidates().contains { $0.id == "bundle" })
    }

    /// An update archive in a throwaway folder: one app per Info.plist, zipped with ditto as a release
    /// is. Each app carries the test runner's own bundle identifier unless its plist names another, so
    /// only the check under test can refuse it. The feed announces build 120.
    private func unpack(_ plists: [[String: String]], currentBuild: Int) throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("obs-update-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: scratch) }
        let apps = scratch.appendingPathComponent("apps")
        for (index, fields) in plists.enumerated() {
            let contents = apps.appendingPathComponent("App\(index).app/Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            var plist = fields
            if plist["CFBundleIdentifier"] == nil { plist["CFBundleIdentifier"] = Bundle.main.bundleIdentifier }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let archive = scratch.appendingPathComponent("update.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", apps.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        let info = try Updater.parseFeed(try feed(["version": "1.1.0", "build": 120, "url": "a.zip",
                                                   "signature": signature]), relativeTo: feedURL)
        _ = try UpdateInstaller.unpack(archive, expecting: info, currentBuild: currentBuild)
    }

    @Test func refusesAnArchiveWithTwoApps() {
        let app = ["CFBundleVersion": "120"]
        #expect(throws: Updater.Failure.badBundle("the archive must contain exactly one app, it has 2")) {
            try unpack([app, app], currentBuild: 100)
        }
    }

    @Test func refusesAnotherApplication() {
        #expect(throws: Updater.Failure.badBundle("it is a different application")) {
            try unpack([["CFBundleIdentifier": "org.example.another", "CFBundleVersion": "120"]], currentBuild: 100)
        }
    }

    @Test func refusesABuildTheFeedDidNotAnnounce() {
        #expect(throws: Updater.Failure.badBundle("its build number is not the one the release announced")) {
            try unpack([["CFBundleVersion": "121"]], currentBuild: 100)
        }
    }

    @Test func refusesABuildThatIsNotNewer() {
        #expect(throws: Updater.Failure.badBundle("it is not newer than this version")) {
            try unpack([["CFBundleVersion": "120"]], currentBuild: 120)
        }
    }

    /// An installed app and an unpacked update in a throwaway folder, as the updater finds them:
    /// Applications/OpenBeosound.app is build 100, scratch/OpenBeosound.app is build 120.
    private func installedAndStaged() throws -> (root: URL, installed: URL, staged: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("obs-swap-\(UUID().uuidString)")
        let installed = root.appendingPathComponent("Applications/OpenBeosound.app")
        let staged = root.appendingPathComponent("scratch/OpenBeosound.app")
        for (app, number) in [(installed, "100"), (staged, "120")] {
            try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": number], format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
        }
        return (root, installed, staged)
    }

    private func build(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
    }

    /// Deletes a throwaway folder, after giving back the write access a test took away.
    private func remove(_ root: URL) {
        let fm = FileManager.default
        for path in [root.path] + (fm.subpaths(atPath: root.path) ?? []).map({ root.appendingPathComponent($0).path }) {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        try? fm.removeItem(at: root)
    }

    @Test func replacesTheAppAndDeletesTheOldOne() throws {
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        var lines: [String] = []
        try UpdateInstaller.swap(installed, with: staged, log: { text, _ in lines.append(text) })
        #expect(build(of: installed) == "120")
        let left = try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(left == ["OpenBeosound.app"])
        #expect(lines.isEmpty)
    }

    /// Moving a bundle needs write access to the bundle as well as to its folder. Without write access to one of
    /// them, the update stops with a message that names the one it cannot write to: before the download
    /// (Updater.install) and again before the swap.
    @Test(arguments: [false, true]) func refusesAnAppItCannotMove(_ lockFolder: Bool) throws {
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        let locked = lockFolder ? installed.deletingLastPathComponent() : installed
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let refusal = lockFolder ? Updater.Failure.notWritable(locked.path) : .bundleNotWritable(locked.path)
        #expect(throws: refusal) { try UpdateInstaller.checkWritable(installed) }
        #expect(throws: refusal) { try UpdateInstaller.swap(installed, with: staged) }
        #expect(build(of: installed) == "100")
        #expect(build(of: staged) == "120")
    }

    /// An app moved or put in the Trash while it runs is no longer at the path it was opened from, although its
    /// folder is writable. The update stops with a message that says so, not one about write access, and puts
    /// nothing at the old path.
    @Test func refusesAnAppThatIsNoLongerAtItsPath() throws {
        let fm = FileManager.default
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        try fm.moveItem(at: installed, to: root.appendingPathComponent("OpenBeosound.app"))
        #expect(fm.isWritableFile(atPath: installed.deletingLastPathComponent().path))
        let refusal = Updater.Failure.bundleGone(installed.path)
        #expect(refusal.localizedDescription.hasPrefix("OpenBeosound is no longer at \(installed.path). "))
        #expect(throws: refusal) { try UpdateInstaller.checkWritable(installed) }
        #expect(throws: refusal) { try UpdateInstaller.swap(installed, with: staged, log: { _, _ in }) }
        #expect(!fm.fileExists(atPath: installed.path))
        #expect(build(of: staged) == "120")
    }

    /// A folder in the old app that this user cannot empty: the swap works, deleting the old app does not.
    /// The new app is in place, so the update must not be reported as failed. What is left of the old app must
    /// not stay beside it: it goes to the folder the new app came from, and the log says where.
    @Test func anOldAppThatCannotBeDeletedDoesNotFailTheUpdate() throws {
        let fm = FileManager.default
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        let resources = installed.appendingPathComponent("Contents/Resources")
        try Data("old".utf8).write(to: resources.appendingPathComponent("Logo.png"))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: resources.path)
        var lines: [(text: String, kind: AppLog.Kind)] = []
        try UpdateInstaller.swap(installed, with: staged, log: { lines.append((text: $0, kind: $1)) })
        #expect(build(of: installed) == "120")
        let beside = try fm.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(beside == ["OpenBeosound.app"])
        let scratch = staged.deletingLastPathComponent()
        let aside = try fm.contentsOfDirectory(atPath: scratch.path).map { scratch.appendingPathComponent($0) }
        #expect(aside.count == 1)
        let left = try #require(aside.first)
        #expect(left.lastPathComponent.hasPrefix("OpenBeosound.app.old-"))
        #expect(fm.fileExists(atPath: left.appendingPathComponent("Contents/Resources/Logo.png").path))
        #expect(lines.count == 1)
        #expect(lines.first?.kind == .warn)
        #expect(lines.first?.text.hasSuffix("What is left of it is in \(left.path)") == true)
    }

    /// An old app that can be neither deleted nor moved, because its own folder is read-only: what is left of
    /// it stays beside the new app, and the log says where. The `replace` here swaps the two apps, then takes
    /// the write access away.
    @Test func saysWhereTheOldAppIsWhenItCannotBeMovedAside() throws {
        let fm = FileManager.default
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        let folder = installed.deletingLastPathComponent()
        var lines: [(text: String, kind: AppLog.Kind)] = []
        try UpdateInstaller.swap(installed, with: staged, log: { lines.append((text: $0, kind: $1)) }) { backupName in
            let backup = folder.appendingPathComponent(backupName)
            try fm.moveItem(at: installed, to: backup)
            try fm.moveItem(at: staged, to: installed)
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backup.path)
        }
        #expect(build(of: installed) == "120")
        let beside = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(beside.count == 2)
        #expect(beside.first == "OpenBeosound.app")
        let name = try #require(beside.last)
        let left = folder.appendingPathComponent(name)
        #expect(name.hasPrefix("OpenBeosound.app.old-"))
        #expect(fm.fileExists(atPath: left.appendingPathComponent("Contents").path))
        let scratch = try fm.contentsOfDirectory(atPath: staged.deletingLastPathComponent().path)
        #expect(scratch.isEmpty)
        #expect(lines.count == 1)
        #expect(lines.first?.kind == .warn)
        #expect(lines.first?.text.hasSuffix("What is left of it is in \(left.path)") == true)
    }

    /// On a volume that cannot swap two items at once, such as HFS+, FileManager moves the old app aside
    /// under the backup name first. If the new one then cannot be moved in, the old one must go back. The
    /// `replace` here does what FileManager does there.
    @Test func putsTheOldAppBackWhenTheNewOneDoesNotArrive() throws {
        let fm = FileManager.default
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        var lines: [String] = []
        #expect(throws: CocoaError.self) {
            try UpdateInstaller.swap(installed, with: staged, log: { text, _ in lines.append(text) }) { backupName in
                try fm.moveItem(at: installed, to: installed.deletingLastPathComponent().appendingPathComponent(backupName))
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        #expect(build(of: installed) == "100")
        let left = try fm.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path)
        #expect(left == ["OpenBeosound.app"])
        #expect(lines.isEmpty)
    }

    /// If the old app cannot be moved back either, here because its folder has become read-only, nothing is at
    /// the app's path and Updater.install deletes the scratch folder with the new app. The log must say where
    /// the old app is.
    @Test func saysWhereTheOldAppIsWhenItCannotBePutBack() throws {
        let fm = FileManager.default
        let (root, installed, staged) = try installedAndStaged()
        defer { remove(root) }
        let folder = installed.deletingLastPathComponent()
        var lines: [(text: String, kind: AppLog.Kind)] = []
        #expect(throws: CocoaError.self) {
            try UpdateInstaller.swap(installed, with: staged, log: { lines.append((text: $0, kind: $1)) }) { backupName in
                try fm.moveItem(at: installed, to: folder.appendingPathComponent(backupName))
                try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        let beside = try fm.contentsOfDirectory(atPath: folder.path)
        #expect(beside.count == 1)
        let name = try #require(beside.first)
        let left = folder.appendingPathComponent(name)
        #expect(name.hasPrefix("OpenBeosound.app.old-"))
        #expect(build(of: left) == "100")
        #expect(lines.count == 1)
        #expect(lines.first?.kind == .warn)
        #expect(lines.first?.text.hasSuffix("It is at \(left.path)") == true)
    }
}
