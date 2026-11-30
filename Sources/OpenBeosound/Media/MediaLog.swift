import Foundation

/// Which test clips the speakers actually downloaded. This is the app's evidence that a test sound
/// played: the speaker fetches the file itself, so a fetch here means it really got the audio.
final class MediaLog: @unchecked Sendable {
    static let shared = MediaLog()
    /// `t` is in milliseconds since 1970, the unit the panel's clock uses.
    struct Fetch { let t: Double; let remote: String; let method: String; let path: String; let status: Int }

    private let lock = NSLock()
    private var entries: [Fetch] = []

    func add(remote: String, method: String, path: String, status: Int) {
        lock.withLock {
            entries.append(Fetch(t: Date().timeIntervalSince1970 * 1000, remote: remote, method: method, path: path, status: status))
            if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        }
    }

    func since(_ epochMilliseconds: Double) -> [Fetch] {
        lock.withLock { entries.filter { $0.t >= epochMilliseconds } }
    }

    /// How many times `file` was downloaded since then. A HEAD is a speaker asking about the file,
    /// not getting it, so only successful GETs count. The same rule as `mediaDownloads` in web/js/cards.js.
    func downloads(of file: String, since epochMilliseconds: Double) -> Int {
        since(epochMilliseconds).filter { $0.method == "GET" && $0.path.hasSuffix("/" + file) && $0.status < 400 }.count
    }
}
