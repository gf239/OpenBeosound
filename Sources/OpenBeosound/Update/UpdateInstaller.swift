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

    /// The bundle to replace, after making sure it is this app's bundle.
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

    /// Replacing the app, or removing it, needs write access to its bundle as well as to the folder that
    /// holds it. The updater checks this before the download; without it, the uninstaller leaves the app
    /// where it is. The bundle must also still be at its path: `Bundle.main` keeps the path the app was
    /// opened from when the app is moved or put in the Trash while it runs.
    static func checkWritable(_ bundle: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundle.path) else { throw Updater.Failure.bundleGone(bundle.path) }
        let folder = bundle.deletingLastPathComponent().path
        guard fm.isWritableFile(atPath: folder) else { throw Updater.Failure.notWritable(folder) }
        guard fm.isWritableFile(atPath: bundle.path) else { throw Updater.Failure.bundleNotWritable(bundle.path) }
    }

    // — verification (unit-tested) ——————————————————————————————————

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
                throw Updater.Failure.downloadFailed(http.statusCode)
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

    static func swap(_ installed: URL, with staged: URL,
                     log: (String, AppLog.Kind) -> Void = { AppLog.shared.add($0, $1) }) throws {
        try swap(installed, with: staged, log: log) { backupName in
            _ = try FileManager.default.replaceItemAt(installed, withItemAt: staged, backupItemName: backupName,
                                                      options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
        }
    }

    /// `replace` puts the new bundle in the old one's place and keeps the old one beside it under the backup
    /// name it is given. The backup is deleted once the new bundle is in place; the update stands even if it
    /// cannot be. What is left of it then moves to the folder the new bundle came from, in Updater.install's
    /// scratch folder on the same volume, or stays beside the app if that move fails too; either way `log`
    /// gets a warning that says where. On a volume that cannot swap two items at once, such as HFS+,
    /// FileManager moves the old bundle aside first: if the new one then does not arrive, the old one is moved
    /// back, or `log` gets a warning that says where it is. Tests pass their own `replace` and `log`.
    static func swap(_ installed: URL, with staged: URL,
                     log: (String, AppLog.Kind) -> Void = { AppLog.shared.add($0, $1) },
                     replace: (_ backupName: String) throws -> Void) throws {
        try checkWritable(installed)
        let fm = FileManager.default
        let backup = installed.deletingLastPathComponent()
            .appendingPathComponent("\(installed.lastPathComponent).old-\(UUID().uuidString.prefix(8))")
        do {
            try replace(backup.lastPathComponent)
        } catch {
            if !fm.fileExists(atPath: installed.path) && fm.fileExists(atPath: backup.path) {
                do {
                    try fm.moveItem(at: backup, to: installed)
                } catch let moveBack {
                    log("update: could not move the old app back: \(moveBack.localizedDescription) It is at \(backup.path)", .warn)
                }
            }
            throw error
        }
        guard fm.fileExists(atPath: backup.path) else { return }
        do {
            try fm.removeItem(at: backup)
        } catch {
            let aside = staged.deletingLastPathComponent().appendingPathComponent(backup.lastPathComponent)
            let left = (try? fm.moveItem(at: backup, to: aside)) == nil ? backup : aside
            log("update: could not delete all of the old app: \(error.localizedDescription) What is left of it is in \(left.path)", .warn)
        }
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
