import Foundation
import ServiceManagement

/// One thing the removal touches: a file, a folder, or a system registration.
struct RemovalItem: Identifiable, Sendable {
    /// Two things cannot be deleted by the running process itself: the bundle it is executing from and
    /// the files it is still writing (the log, and the preferences cfprefsd rewrites at exit). Those are
    /// handed to a small shell helper that waits for this process to be gone — the same PID-polling
    /// idea the updater uses to relaunch — so "removed" never means "removed, and then written again".
    enum When: String, Sendable { case now, onQuit }

    let id: String
    let title: String
    let detail: String          // what it holds, in plain words
    let path: URL?              // nil for the login-item registration
    let when: When
    var bytes: Int64 = 0
    var exists = false

    /// Home-relative, the way the user reads their own disk.
    var displayPath: String {
        guard let path else { return "System registration, not a file" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.path.hasPrefix(home) ? "~" + String(path.path.dropFirst(home.count)) : path.path
    }
}

/// The app and the data it keeps on this Mac, in one list. Built from paths only — no I/O — so the
/// list itself is the auditable answer to "what would you delete?", and measuring or deleting
/// it is a separate step.
enum RemovalPlan {
    static func candidates() -> [RemovalItem] {
        let fm = FileManager.default
        let id = Bundle.main.bundleIdentifier ?? "com.openbeosound.app"
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first
        func lib(_ components: String) -> URL? { library?.appendingPathComponent(components) }

        return [
            RemovalItem(id: "support", title: "Test sounds and speech clips",
                        detail: "The WAV clips the app renders for the speakers to fetch.",
                        path: lib("Application Support/OpenBeosound"), when: .now),
            RemovalItem(id: "webkit", title: "Panel data",
                        detail: "What the full panel stored in its web view: saved speakers and window layout.",
                        path: lib("WebKit/\(id)"), when: .onQuit),
            RemovalItem(id: "caches", title: "Caches",
                        detail: "Throwaway files macOS let the app keep between launches.",
                        path: lib("Caches/\(id)"), when: .onQuit),
            RemovalItem(id: "http", title: "Network cache",
                        detail: "Responses and cookies from the app's own HTTP requests.",
                        path: lib("HTTPStorages/\(id)"), when: .onQuit),
            RemovalItem(id: "cookies", title: "Network cookies",
                        detail: "The cookie file that sits beside the network cache.",
                        path: lib("HTTPStorages/\(id).binarycookies"), when: .onQuit),
            RemovalItem(id: "state", title: "Saved window state",
                        detail: "Where macOS remembered this app's windows for the next launch.",
                        path: lib("Saved Application State/\(id).savedState"), when: .onQuit),
            RemovalItem(id: "login", title: "Start at login",
                        detail: "The registration in \(Settings.loginItemsPane).",
                        path: nil, when: .now),
            RemovalItem(id: "prefs", title: "Settings",
                        detail: "The whole preferences file: saved speakers, ports, appearance.",
                        path: lib("Preferences/\(id).plist"), when: .onQuit),
            RemovalItem(id: "log", title: "Log file",
                        detail: "The app's log, which it is still writing to.",
                        path: AppLog.fileURL, when: .onQuit),
        ] + bundleItem()
    }

    /// The app itself, only when this process runs from an OpenBeosound .app bundle. A binary
    /// started from elsewhere (a build folder, a test runner) has no bundle of its own to remove, and
    /// its containing folder must never be mistaken for one.
    private static func bundleItem() -> [RemovalItem] {
        guard let bundle = try? UpdateInstaller.installedBundle() else { return [] }
        return [RemovalItem(id: "bundle", title: "App",
                            detail: "The app that is running now.",
                            path: bundle, when: .onQuit)]
    }
}

/// The file work behind the removal. A plain enum with no actor of its own, for the same reason
/// UpdateInstaller is one: measuring a folder tree and deleting it are blocking calls, and awaiting
/// them from MainActor-isolated code runs them on the global executor instead of on the main thread,
/// so the window keeps drawing its log while the disk work happens.
enum RemovalIO {
    static func measure(_ items: [RemovalItem]) async -> [RemovalItem] {
        items.map { item in
            var measured = item
            guard let path = item.path else {
                measured.exists = Settings.loginItemRegistered(SMAppService.mainApp.status)
                return measured
            }
            measured.exists = FileManager.default.fileExists(atPath: path.path)
            measured.bytes = measured.exists ? size(of: path) : 0
            return measured
        }
    }

    /// Allocated size, counting hidden files.
    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey]
        func bytes(_ file: URL) -> Int64 {
            let values = try? file.resourceValues(forKeys: Set(keys))
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard isDirectory.boolValue else { return bytes(url) }
        var total: Int64 = 0
        if let walk = fm.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let file as URL in walk { total += bytes(file) }
        }
        return total
    }

    static func remove(_ url: URL) async throws {
        try FileManager.default.removeItem(at: url)
    }

    /// The titles of the rows still in place after the removal: a file or folder still on the disk, a login item
    /// still registered.
    static func stillPresent(_ items: [RemovalItem]) async -> [String] {
        items.compactMap { item in
            guard let path = item.path else {
                return Settings.loginItemRegistered(SMAppService.mainApp.status) ? item.title : nil
            }
            return FileManager.default.fileExists(atPath: path.path) ? item.title : nil
        }
    }
}
