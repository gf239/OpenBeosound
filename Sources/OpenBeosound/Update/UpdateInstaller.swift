import CryptoKit
import Foundation

/// Download, verify, unpack and swap. A plain enum with no actor, so its `async` functions run off the
/// main thread when awaited from the main-actor `Updater`.
enum UpdateInstaller {
    /// Updates are fetched with redirects allowed only to other https URLs (release assets live
    /// on a CDN behind a redirect).
    static let session = URLSession(configuration: .ephemeral, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)

    private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url?.scheme?.lowercased() == "https" ? request : nil
        }
    }

    // — the running app —————————————————————————————————————————————

    /// The bundle to replace, after making sure it really is this app's bundle.
    static func installedBundle() throws -> URL {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil,
              Bundle.main.executableURL?.resolvingSymlinksInPath().path.hasPrefix(bundle.path + "/Contents/MacOS/") == true else {
            throw Updater.Failure.notABundle
        }
        if bundle.path.contains("/AppTranslocation/") { throw Updater.Failure.translocated }
        return bundle
    }

    // — verification (pure, unit-tested) ———————————————————————————————————

    static func verify(_ archive: Data, signature: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: archive)
    }

    /// "14.0" ≤ the running system?
    static func systemSatisfies(_ minimum: String?) -> Bool {
        guard let minimum, !minimum.isEmpty else { return true }
        let parts = minimum.split(separator: ".").map { Int($0) ?? 0 }
        let need = OperatingSystemVersion(majorVersion: parts.first ?? 0,
                                          minorVersion: parts.count > 1 ? parts[1] : 0,
                                          patchVersion: parts.count > 2 ? parts[2] : 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(need)
    }

    // — steps ———————————————————————————————————————————————————————

    /// Downloads the archive into `scratch` and checks its signature before anything reads it.
    static func fetch(_ info: UpdateInfo, publicKey: Data, into scratch: URL) async throws -> URL {
        let archive = scratch.appendingPathComponent("update.zip")
        if info.url.isFileURL {
            try FileManager.default.copyItem(at: info.url, to: archive)
        } else {
            let (temporary, response) = try await session.download(for: URLRequest(url: info.url, timeoutInterval: 120))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Updater.Failure.badFeed("the download server answered \(http.statusCode)")
            }
            try FileManager.default.moveItem(at: temporary, to: archive)
        }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard verify(data, signature: info.signature, publicKey: publicKey) else {
            throw Updater.Failure.badSignature
        }
        return archive
    }

    /// Unpacks the verified archive and checks the bundle inside it.
    static func unpack(_ archive: URL, expecting info: UpdateInfo, currentBuild: Int) throws -> URL {
        let out = archive.deletingLastPathComponent().appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, out.path])

        let apps = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else {
            throw Updater.Failure.badBundle("the archive must contain exactly one app, it has \(apps.count)")
        }
        guard let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw Updater.Failure.badBundle("it has no readable Info.plist")
        }
        guard plist["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw Updater.Failure.badBundle("it is a different application")
        }
        guard let build = Int(plist["CFBundleVersion"] as? String ?? ""), build == info.build else {
            throw Updater.Failure.badBundle("its build number is not the one the release announced")
        }
        guard build > currentBuild else {
            throw Updater.Failure.badBundle("it is not newer than this version")
        }
        guard systemSatisfies(plist["LSMinimumSystemVersion"] as? String) else {
            throw Updater.Failure.systemTooOld(plist["LSMinimumSystemVersion"] as? String ?? "")
        }
        // The archive's signature is verified, so the quarantine flag adds nothing but a second prompt.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        return app
    }

    static func swap(_ installed: URL, with staged: URL) throws {
        guard FileManager.default.isWritableFile(atPath: installed.deletingLastPathComponent().path) else {
            throw Updater.Failure.notWritable(installed.deletingLastPathComponent().path)
        }
        _ = try FileManager.default.replaceItemAt(installed, withItemAt: staged,
                                                  backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Updater.Failure.toolFailed((tool as NSString).lastPathComponent, p.terminationStatus)
        }
        return String(data: output, encoding: .utf8) ?? ""
    }
}
