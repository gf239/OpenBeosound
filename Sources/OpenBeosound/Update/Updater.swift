import AppKit
import Combine
import Foundation

/// One release, as described by the feed.
///
/// The feed is one JSON object, published next to the release archive:
/// {
///   "version": "1.1.0",                 // shown to the user
///   "build": 120,                       // compared to decide what is newer
///   "notes": "What changed",
///   "url": "OpenBeosound-1.1.0.zip",     // absolute, or relative to the feed
///   "signature": "<base64 Ed25519 signature of the zip>",
///   "published": "2026-12-01T12:00:00Z", // not read by the app
///   "minimumSystemVersion": "14.0"
/// }
///
/// The signature is checked against the public key built into the app (Info.plist
/// `OBSUpdatePublicKey`), so neither the feed host nor the network can hand this Mac a different app.
struct UpdateInfo: Equatable {
    let version: String
    let build: Int
    let notes: String
    let url: URL
    let signature: Data
    let minimumSystemVersion: String?
}

/// What the app keeps of the release a check found: enough to name it after a relaunch, nothing to install it
/// with. Installing it takes a new check, which reads the download's address and signature from the feed again.
/// Debug and release builds share their settings, so the feed that named the release is kept too: a build with
/// another feed, such as a debug build's file:// one, does not name it.
struct FoundUpdate: Equatable {
    let version: String
    let build: Int
    let minimumSystemVersion: String?
    let feed: String
}

enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(Date)
    /// A newer build is out, but it needs a newer macOS than this Mac runs. Not a failed check.
    case needsNewerMacOS(version: String, minimum: String, checked: Date)
    case available(UpdateInfo)
    case downloading
    case installing
    /// `releasesPage`: the message sends the user to the project's releases page.
    case failed(String, releasesPage: Bool)
    case readyToRelaunch
}

/// Where updates come from. Both values are set when a release is built (scripts/build-app.sh);
/// a build without them has updates switched off.
struct UpdateConfig {
    let feed: URL
    let publicKey: Data

    static let current: UpdateConfig? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let feedString = info["OBSUpdateFeed"] as? String, let feed = URL(string: feedString),
              let keyString = info["OBSUpdatePublicKey"] as? String,
              let key = Data(base64Encoded: keyString), key.count == 32 else { return nil }
        guard feed.scheme?.lowercased() == "https" || Updater.allowsFileFeeds && feed.isFileURL else { return nil }
        return UpdateConfig(feed: feed, publicKey: key)
    }()
}

/// Updates the app in place from the release feed. No third-party framework; with no feed in the
/// build, or with automatic checks off and no manual check, it never touches the network.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    /// Debug builds also accept a file:// feed and download, so an update can be tried from a local
    /// folder: `scripts/build-app.sh --debug` with UPDATE_FEED set to a file:// URL and UPDATE_PUBLIC_KEY.
    #if DEBUG
    nonisolated static let allowsFileFeeds = true
    #else
    nonisolated static let allowsFileFeeds = false
    #endif

    @Published private(set) var status: UpdateStatus = .idle

    let config: UpdateConfig?
    var isAvailable: Bool { config != nil }

    /// The app has one updater, `shared`; a test gives its own the configuration and the status it needs.
    init(config: UpdateConfig? = UpdateConfig.current, status: UpdateStatus = .idle) {
        self.config = config
        self.status = status
    }

    enum Failure: LocalizedError, Equatable {
        case notConfigured, badFeed(String), downloadFailed(Int), badSignature, systemTooOld(String)
        case badBundle(String), notABundle, translocated, notWritable(String), toolFailed(String, Int32)
        case bundleGone(String), bundleNotWritable(String)
        var errorDescription: String? {
            switch self {
            case .notConfigured:        return "Updates are turned off in this build. Download new versions from the project's releases page."
            case .badFeed(let m):       return "The update information could not be used: \(m)."
            case .downloadFailed(let code): return "The download failed: the server answered \(code)."
            case .badSignature:         return "The download is not signed by the OpenBeosound release key, so it was discarded."
            case .systemTooOld(let v):  return "This update needs macOS \(v) or later."
            case .badBundle(let m):     return "The downloaded app was rejected: \(m)."
            case .notABundle:           return "OpenBeosound is not running from an app bundle, so it cannot update itself."
            case .translocated:         return "Move OpenBeosound to your Applications folder. Then quit it, open it from there and try again."
            case .bundleGone(let p):    return "OpenBeosound is no longer at \(p). Quit it and open it from where it is now, then try again. If it is in the Trash, take it out first."
            case .notWritable(let p):   return "OpenBeosound cannot replace itself in \(p). Move it to a folder you can write to, such as the Applications folder in your home folder. Then quit it, open it from there and try again."
            case .bundleNotWritable(let p): return "OpenBeosound cannot replace itself: you cannot write to \(p). Download the new version from the project's releases page and replace the app with it."
            case .toolFailed(let t, let code): return "The update was not installed: \(t) failed with status \(code). The app is unchanged."
            }
        }

        /// True when the message sends the user to the project's releases page.
        var sendsToReleasesPage: Bool {
            switch self {
            case .notConfigured, .bundleNotWritable: return true
            default: return false
            }
        }
    }

    /// The status after `error`: its message, and whether that sends the user to the releases page.
    nonisolated static func failed(_ error: Error) -> UpdateStatus {
        .failed(error.localizedDescription, releasesPage: (error as? Failure)?.sendsToReleasesPage ?? false)
    }

    // — checking ————————————————————————————————————————————————

    private var scheduleTask: Task<Void, Never>?

    /// Re-evaluates every hour; checkIfDue() decides whether the chosen interval has passed.
    func startSchedule() {
        guard scheduleTask == nil, isAvailable else { return }
        scheduleTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(nanoseconds: 3600 * 1_000_000_000)
            }
        }
    }

    func checkIfDue() async {
        guard isAvailable, let interval = Settings.shared.updateCheck.seconds else { return }
        if let last = Settings.shared.lastUpdateCheck, Date().timeIntervalSince(last) < interval { return }
        await check(manual: false)
    }

    func check(manual: Bool) async {
        guard !busy else { return }
        guard let config else {
            if manual { status = Self.failed(Failure.notConfigured) }
            return
        }
        status = .checking
        do {
            let data: Data
            if config.feed.isFileURL {
                data = try await Blocking.run { try Data(contentsOf: config.feed) }
            } else {
                let request = URLRequest(url: config.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                let (body, response) = try await UpdateInstaller.session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw Failure.badFeed("the server answered \(http.statusCode)")
                }
                data = body
            }
            let info = try Self.parseFeed(data, relativeTo: config.feed)
            let current = Int(Version.build) ?? 0
            Settings.shared.lastUpdateCheck = Date()
            Settings.shared.foundUpdate = Self.kept(from: info, feed: config.feed)
            status = Self.outcome(of: info, currentBuild: current, at: Date())
            if case .available = status {
                AppLog.shared.add("update available: \(info.version) build \(info.build)", .good)
            } else if case .needsNewerMacOS(_, let minimum, _) = status {
                AppLog.shared.add("update \(info.version) build \(info.build) not offered: it needs macOS \(minimum) or later")
            }
        } catch {
            status = Self.failed(error)
            AppLog.shared.add("update check failed: \(error.localizedDescription)", .warn)
        }
    }

    /// What a check that read `info` shows. When the newer build needs a newer macOS, it says so rather than
    /// "Up to date". It reads nothing but its arguments and the running macOS version, so it is unit-tested.
    nonisolated static func outcome(of info: UpdateInfo, currentBuild: Int, at date: Date) -> UpdateStatus {
        guard info.build > currentBuild else { return .upToDate(date) }
        if let minimum = info.minimumSystemVersion, !UpdateInstaller.systemSatisfies(minimum) {
            return .needsNewerMacOS(version: info.version, minimum: minimum, checked: date)
        }
        return .available(info)
    }

    /// What a check that read `info` from `feed` keeps for later: the release, newer than the build that ran the
    /// check or not, also when it needs a newer macOS. Builds with other numbers share their settings, so `found`
    /// decides which build names it.
    nonisolated static func kept(from info: UpdateInfo, feed: URL) -> FoundUpdate {
        FoundUpdate(version: info.version, build: info.build, minimumSystemVersion: info.minimumSystemVersion,
                    feed: feed.absoluteString)
    }

    /// What the Updates pane says before this run's first check. The time of the last successful check is kept
    /// between runs, and so is the release it found, so after a relaunch the pane gives the time, and the release
    /// too while this build names it (`found`), rather than claim that no check was made, or that the last one
    /// found nothing. The time is kept without the feed, so when the last successful check read another feed,
    /// such as a debug build's, the pane gives the time alone.
    nonisolated static func idleText(lastCheck: Date?, found: FoundUpdate?) -> String {
        guard let lastCheck else { return "Not checked yet." }
        let checked = "Last checked \(TimeText.stamp(lastCheck))."
        guard let found else { return checked }
        if let minimum = found.minimumSystemVersion, !UpdateInstaller.systemSatisfies(minimum) {
            return "OpenBeosound \(found.version) needs macOS \(minimum) or later. \(checked)"
        }
        return "Version \(found.version) was available. \(checked)"
    }

    /// The kept release that a build with `feed` names: one that this feed named and that is newer than `build`.
    /// Once that release or a newer build runs, it is old news. Nil with updates turned off, which is no feed.
    nonisolated static func found(_ kept: FoundUpdate?, feed: URL?, build: Int) -> FoundUpdate? {
        guard let kept, let feed, kept.feed == feed.absoluteString, kept.build > build else { return nil }
        return kept
    }

    /// The version the menu offers: the one this run's check found or, before this run's first check and after a
    /// failed check or install, the kept release this build names (`found`), if it fits this Mac's macOS. Choosing
    /// it checks again, and that check offers the install if it finds a newer release that fits.
    nonisolated static func offered(status: UpdateStatus, found: FoundUpdate?) -> String? {
        switch status {
        case .available(let info): return info.version
        case .idle, .failed: return found.flatMap { UpdateInstaller.systemSatisfies($0.minimumSystemVersion) ? $0.version : nil }
        default: return nil
        }
    }

    /// Reads the feed. Pure, so it is unit-tested.
    nonisolated static func parseFeed(_ data: Data, relativeTo feed: URL) throws -> UpdateInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.badFeed("it is not a JSON object")
        }
        guard let version = object["version"] as? String, !version.isEmpty,
              let build = object["build"] as? Int,
              let link = object["url"] as? String, let url = URL(string: link, relativeTo: feed)?.absoluteURL,
              let signatureText = object["signature"] as? String,
              let signature = Data(base64Encoded: signatureText), signature.count == 64 else {
            throw Failure.badFeed("version, build, url and signature are required")
        }
        let scheme = url.scheme?.lowercased()
        guard scheme == "https" || allowsFileFeeds && scheme == "file" else {
            throw Failure.badFeed("the download must be https")
        }
        return UpdateInfo(version: version, build: build, notes: object["notes"] as? String ?? "", url: url,
                          signature: signature, minimumSystemVersion: object["minimumSystemVersion"] as? String)
    }

    // — installing ————————————————————————————————————————————————

    /// Downloads, verifies, swaps the bundle and relaunches. Only ever runs when the user asks.
    func install(_ info: UpdateInfo) async {
        guard let config else { return }
        status = .downloading
        var scratch: URL?
        do {
            let installed = try UpdateInstaller.installedBundle()
            try UpdateInstaller.checkWritable(installed)
            // Staged on the same volume as the app, so the final swap is a rename.
            let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: installed, create: true)
            scratch = dir
            let archive = try await UpdateInstaller.fetch(info, publicKey: config.publicKey, into: dir)
            status = .installing
            let current = Int(Version.build) ?? 0
            let staged = try await Blocking.run { try UpdateInstaller.unpack(archive, expecting: info, currentBuild: current) }
            try await Blocking.run { try UpdateInstaller.swap(installed, with: staged) }
            try? FileManager.default.removeItem(at: dir)
            status = .readyToRelaunch
            AppLog.shared.add("update \(info.version) installed; relaunching", .good)
            relaunch(installed)
        } catch {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
            status = Self.failed(error)
            AppLog.shared.add("update failed: \(error.localizedDescription)", .error)
        }
    }

    /// Opens the new bundle once this process has exited, so the new instance can bind the same
    /// fixed test-sound port. The path is an argument, never part of the script.
    private func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n "$2""#,
                          "openbeosound-relaunch", String(pid), app.path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

// The Updates pane shows one sentence, the releases link when that sentence sends the user there, whether
// something can be installed and whether work is in progress.
extension Updater {
    var statusText: String {
        switch status {
        case .idle:
            return isAvailable ? Self.idleText(lastCheck: Settings.shared.lastUpdateCheck, found: found) : Failure.notConfigured.localizedDescription
        case .checking:            return "Checking for updates…"
        case .upToDate(let when):  return "Up to date. Last checked \(TimeText.stamp(when))."
        case .needsNewerMacOS(let version, let minimum, let when):
            return "OpenBeosound \(version) needs macOS \(minimum) or later. Last checked \(TimeText.stamp(when))."
        case .available(let info):
            let notes = info.notes.isEmpty ? "" : "\n\n\(info.notes)"
            return "Version \(info.version) is available.\(notes)"
        case .downloading:         return "Downloading…"
        case .installing:          return "Verifying and installing…"
        case .failed(let message, _): return message
        case .readyToRelaunch:     return "Installed. Restarting…"
        }
    }

    var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }

    /// True when the status text sends the user to the project's releases page: updates are off in this build,
    /// or a failure's message says to download from there.
    var showsReleasesLink: Bool {
        if case .failed(_, releasesPage: true) = status { return true }
        return !isAvailable
    }

    var busy: Bool {
        switch status {
        case .checking, .downloading, .installing, .readyToRelaunch: return true
        default: return false
        }
    }

    var availableVersion: String? {
        if case .available(let info) = status { return info.version }
        return nil
    }

    /// The release the last successful check found, in this run or an earlier one, while it is newer than this
    /// build. Nil in a build with updates turned off, and for a release that another feed named.
    var found: FoundUpdate? { Self.found(Settings.shared.foundUpdate, feed: config?.feed, build: Int(Version.build) ?? 0) }

    var offeredVersion: String? { Self.offered(status: status, found: found) }

    func checkNow() { Task { await check(manual: true) } }

    func installAndRelaunch() {
        guard case .available(let info) = status else { return }
        Task { await install(info) }
    }
}
