import CryptoKit
import Foundation
import Testing
@testable import OpenBeosound

@Suite @MainActor struct UpdaterTests {
    private let feedURL = URL(string: "https://github.com/owner/OpenBeosound/releases/latest/download/appcast.json")!
    private let signature = Data(repeating: 7, count: 64).base64EncodedString()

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
}
