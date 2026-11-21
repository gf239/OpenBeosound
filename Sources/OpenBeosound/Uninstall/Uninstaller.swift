import AppKit
import Combine
import Foundation

/// Removes the app and everything it has written, and says out loud what it is doing while it does it.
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
    /// Recoverable by default: the Trash is one keystroke from undo, `rm -rf` is not.
    @Published var moveToTrash = true

    var liveItems: [RemovalItem] { items.filter { $0.when == .now } }
    var onQuitItems: [RemovalItem] { items.filter { $0.when == .onQuit } }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var foundCount: Int { items.filter(\.exists).count }

    /// True when the bundle's folder cannot be written to, so the helper could not remove the app.
    var bundleBlocked: Bool {
        guard let bundle = items.first(where: { $0.id == "bundle" })?.path else { return false }
        return !FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }

    /// Re-reads the disk. Cheap enough to run every time the sheet opens, so the numbers are never stale.
    func scan() async {
        scanning = true
        phase = .review
        lines = []
        freed = 0
        items = await RemovalIO.measure(RemovalPlan.candidates())
        scanning = false
    }

    func removeEverything() async {
        guard phase == .review else { return }
        phase = .working
        say(.note, "Removal started. \(foundCount) of \(items.count) locations are present on this Mac.")

        for item in liveItems {
            guard item.exists else {
                say(.skip, "not present — \(item.displayPath)")
                continue
            }
            if item.path == nil {                       // the login-item registration
                say(.step, "unregistering the login item…")
                if let problem = Settings.shared.setStartAtLogin(false) {
                    say(.fail, problem)
                } else {
                    say(.ok, "login item unregistered")
                }
                continue
            }
            guard let path = item.path else { continue }
            say(.step, "removing \(item.title) — \(item.displayPath)")
            do {
                try await RemovalIO.remove(path)
                freed += item.bytes
                say(.ok, "removed \(item.displayPath) (\(Self.size(item.bytes)))")
            } catch {
                say(.fail, "could not remove \(item.displayPath): \(error.localizedDescription)")
            }
        }

        // The preferences file is rewritten from memory when the process exits, so clearing the live
        // domain here is what actually empties it; the helper deletes the file itself afterwards.
        say(.step, "clearing saved settings…")
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            say(.ok, "settings cleared from memory (\(domain))")
        }

        let left = await RemovalIO.stillPresent(liveItems)
        if left.isEmpty {
            say(.ok, "verified: nothing left of the \(liveItems.count) locations removable while running")
        } else {
            say(.fail, "still present after removal: \(left.joined(separator: ", "))")
        }
        say(.note, "Freed \(Self.size(freed)). The last \(onQuitItems.count) items are removed the moment this app quits.")
        phase = .finished
    }

    /// Hands the rest to a shell helper that waits for this process to disappear, then quits.
    func finishAndQuit() {
        let paths = onQuitItems.compactMap(\.path).map(\.path)
        guard !paths.isEmpty else { NSApp.terminate(nil); return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Paths arrive as arguments, never interpolated into the script, so a space or a quote in a
        // path cannot turn into shell syntax. "$@" keeps them separate; the app bundle is last.
        task.arguments = ["-c", Self.helperScript(trash: moveToTrash), "openbeosound-remove"] + paths
        try? task.run()
        NSApp.terminate(nil)
    }

    /// The exact script the helper runs, shown to the user before they agree to any of it.
    /// Trashing keeps the real name so the Trash still shows "OpenBeosound.app" (a plain move records no
    /// original location, so Finder cannot offer Put Back);
    /// only a name already taken in the Trash gets a UTC stamp in front of it.
    static func helperScript(trash: Bool) -> String {
        let bundle = trash
            ? """
                  name="$(/usr/bin/basename "$f")"
                  dest="$HOME/.Trash/$name"
                  [ -e "$dest" ] && dest="$HOME/.Trash/$(/bin/date -u +%Y%m%d-%H%M%S)-$name"
                  /bin/mv "$f" "$dest"
              """
            : "      /bin/rm -rf \"$f\""
        return """
        while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done
        for f in "$@"; do
          case "$f" in
            *.app)
        \(bundle)
              ;;
            *) /bin/rm -rf "$f" ;;
          esac
        done
        """
    }

    var logText: String {
        lines.map { "\(TimeText.stamp($0.at))  \($0.text)" }.joined(separator: "\n")
    }

    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logText, forType: .string)
    }

    static func size(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func say(_ kind: Line.Kind, _ text: String) {
        lines.append(Line(kind: kind, text: text))
    }
}

#if PREVIEW
// Only the offscreen render harness compiles this: it must not delete anything to draw the finished log.
extension Uninstaller {
    func preview(items: [RemovalItem], lines: [Line], phase: Phase, freed: Int64) {
        self.items = items
        self.lines = lines
        self.phase = phase
        self.freed = freed
    }
}
#endif
