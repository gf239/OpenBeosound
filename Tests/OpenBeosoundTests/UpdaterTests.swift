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
        #expect(info.published != nil)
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
}
