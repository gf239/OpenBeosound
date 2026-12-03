import AppKit
import Combine
import Foundation

/// Removes the app and the data it keeps on this Mac, and logs each step while it does it.
/// Nothing is deleted until the user has seen the list, the sizes and the exact commands that run after
/// the app quits.
@MainActor
final class Uninstaller: ObservableObject {
    static let shared = Uninstaller()

    enum Phase: Equatable { case review, working, finished }

    struct Line: Identifiable {
        enum Kind { case step, ok, skip, fail, note }
        let id = UUID()
        let at = Date()
        let kind: Kind
        let text: String
    }

    @Published private(set) var items: [RemovalItem] = []
    @Published private(set) var lines: [Line] = []
    @Published private(set) var phase: Phase = .review
    @Published private(set) var scanning = false
    @Published private(set) var freed: Int64 = 0
    /// Failure lines logged in this run: one per failed removal, and one more when the check that follows
    /// finds anything still present. It is not the number of items that failed, so the summary does not give it.
    @Published private(set) var failures = 0
    /// Recoverable by default: the app can be dragged back out of the Trash; `rm -rf` cannot be undone.
    @Published var moveToTrash = true
    /// True when the bundle or its folder was not writable when the list was read, so the helper could not
    /// remove the app. Read once per scan, with the list; `helperArguments` reads the disk again at quit.
    @Published private(set) var bundleBlocked = false

    /// The app has one uninstaller, `shared`; a test gives its own the list it needs.
    init(items: [RemovalItem] = []) {
        take(items)
    }

    /// Every row except the app's while the app stays where it is: what goes, and all that the sheet and the
    /// log count.
    var goingItems: [RemovalItem] { appStays ? items.filter { $0.id != "bundle" } : items }
    /// The app's row while the app or its folder is not writable, so the app stays where it is.
    var stayingItems: [RemovalItem] { bundleBlocked ? items.filter { $0.id == "bundle" } : [] }
    var liveItems: [RemovalItem] { goingItems.filter { $0.when == .now } }
    var onQuitItems: [RemovalItem] { goingItems.filter { $0.when == .onQuit } }
    var totalBytes: Int64 { goingItems.reduce(0) { $0 + $1.bytes } }
    var foundCount: Int { goingItems.filter(\.exists).count }
    /// How many of the rows that go when the user clicks Quit and finish are on the disk.
    var onQuitCount: Int { onQuitItems.filter(\.exists).count }
    /// "1 item goes", "3 items go": what the sheet and the log say goes when the user clicks Quit and finish.
    var onQuitText: String { onQuitCount == 1 ? "1 item goes" : "\(onQuitCount) items go" }

    /// True when the bundle or its folder cannot be written to, so the helper could not remove the app. A bundle
    /// that is no longer at its path, moved or put in the Trash while the app runs, is not blocked, although
    /// `checkWritable` refuses it too.
    static func blocked(_ items: [RemovalItem]) -> Bool {
        guard let bundle = items.first(where: { $0.id == "bundle" })?.path,
              FileManager.default.fileExists(atPath: bundle.path) else { return false }
        do { try UpdateInstaller.checkWritable(bundle); return false } catch { return true }
    }

    /// True when the app was no longer at the path it was opened from when the list was read: it was moved,
    /// put in the Trash or deleted while it runs. Neither `goingItems` nor `stayingItems` then holds its row.
    var bundleGone: Bool { items.contains { $0.id == "bundle" && !$0.exists } }

    /// True when the removal leaves the app itself in place: when the list has no row for it, when the app is
    /// no longer at its path and when the app or its folder is not writable. False until the first scan has
    /// filled the list.
    var appStays: Bool {
        guard let app = items.first(where: { $0.id == "bundle" }) else { return !items.isEmpty }
        return !app.exists || bundleBlocked
    }

    /// True when macOS runs the app from a temporary location, as it does with a downloaded app opened
    /// before it was moved. The list then has no row for the app.
    var translocated: Bool {
        do { _ = try UpdateInstaller.installedBundle(); return false }
        catch { return (error as? Updater.Failure) == .translocated }
    }

    /// Re-reads the disk. Cheap enough to run every time the sheet opens, so the numbers are never stale.
    func scan() async {
        scanning = true
        phase = .review
        lines = []
        freed = 0
        failures = 0
        take(await RemovalIO.measure(RemovalPlan.candidates()))
        scanning = false
    }

    /// Takes a list read from the disk, and reads with it whether the app's bundle is blocked.
    private func take(_ list: [RemovalItem]) {
        items = list
        bundleBlocked = Self.blocked(list)
    }

    func removeEverything() async {
        guard phase == .review else { return }
        phase = .working
        log(.note, "Removal started. \(foundCount) of \(goingItems.count) locations are present on this Mac.")

        for item in liveItems {
            guard item.exists else {
                log(.skip, item.path == nil ? "the login item is not registered" : "not present: \(item.displayPath)")
                continue
            }
            if item.path == nil {                       // the login-item registration
                log(.step, "unregistering the login item…")
                if let problem = Settings.shared.setStartAtLogin(false) {
                    log(.fail, problem)
                } else {
                    log(.ok, "login item unregistered")
                }
                continue
            }
            guard let path = item.path else { continue }
            log(.step, "removing \(item.title): \(item.displayPath)")
            do {
                try await RemovalIO.remove(path)
                freed += item.bytes
                log(.ok, "removed \(item.displayPath) (\(Self.size(item.bytes)))")
            } catch {
                log(.fail, "could not remove \(item.displayPath): \(error.localizedDescription)")
            }
        }

        let left = await RemovalIO.stillPresent(liveItems)
        if left.isEmpty {
            log(.ok, "verified: nothing left of the \(liveItems.count) locations removable while running")
        } else {
            log(.fail, "still present after removal: \(left.joined(separator: ", "))")
        }
        log(.note, "Freed \(Self.size(freed)). \(onQuitText) when you click Quit and finish.")
        phase = .finished
    }

    /// Hands the rest to a shell helper that waits for this process to disappear, then quits.
    func finishAndQuit() {
        // The settings go now, not earlier: until this button they are listed as still in place. The
        // preferences file is rewritten from memory when the process exits, so clearing the live
        // domain is what empties it; the helper deletes the file itself afterwards.
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", Self.helperScript(trash: moveToTrash), "openbeosound-remove"]
            + Self.helperArguments(onQuitItems)
        try? task.run()
        NSApp.terminate(nil)
    }

    /// The helper's arguments: the app bundle first, then every other path. The first is empty when `items`
    /// has no row for the app, as `onQuitItems` has none while the app stays, and when the bundle is blocked
    /// by the time the app quits, where `rm -rf` would empty the bundle but leave it in place. Paths arrive as
    /// arguments, never interpolated into the script, so a space or a quote in a path cannot turn into shell
    /// syntax.
    static func helperArguments(_ items: [RemovalItem]) -> [String] {
        let bundle = blocked(items) ? "" : items.first { $0.id == "bundle" }?.path?.path ?? ""
        return [bundle] + items.filter { $0.id != "bundle" }.compactMap(\.path).map(\.path)
    }

    /// The exact script the helper runs, shown to the user before they agree to any of it.
    /// Trashing keeps the real name so the Trash still shows "OpenBeosound.app" (a plain move records no
    /// original location, so Finder cannot offer Put Back);
    /// only a name already taken in the Trash gets a UTC stamp in front of it.
    ///
    /// The bundle is told apart by its position, not by its name: a data folder's name can end in
    /// ".app" too.
    static func helperScript(trash: Bool, waitFor pid: Int32 = ProcessInfo.processInfo.processIdentifier) -> String {
        let bundle = trash
            ? """
                name="$(/usr/bin/basename "$app")"
                dest="$HOME/.Trash/$name"
                [ -e "$dest" ] && dest="$HOME/.Trash/$(/bin/date -u +%Y%m%d-%H%M%S)-$name"
                /bin/mv "$app" "$dest"
              """
            : "  /bin/rm -rf \"$app\""
        return """
        while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done
        app="$1"; shift
        for f in "$@"; do /bin/rm -rf "$f"; done
        if [ -n "$app" ]; then
        \(bundle)
        fi
        """
    }

    var logText: String {
        lines.map { "\(TimeText.stamp($0.at))  \($0.text)" }.joined(separator: "\n")
    }

    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logText, forType: .string)
    }

    /// A size in the app's own English, whatever the Mac's region: "10.8 MB", as every other number
    /// the app shows, where a region with a decimal comma would otherwise write "10,8 MB".
    static func size(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 bytes" : bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))
    }

    private func log(_ kind: Line.Kind, _ text: String) {
        if kind == .fail { failures += 1 }
        lines.append(Line(kind: kind, text: text))
    }
}
