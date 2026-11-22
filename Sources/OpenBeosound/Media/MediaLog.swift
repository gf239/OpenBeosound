import Foundation

/// Which test clips the speakers actually downloaded. This is the app's evidence that a test sound
/// played: the speaker fetches the file itself, so a fetch here means it really got the audio.
final class MediaLog: @unchecked Sendable {
    static let shared = MediaLog()
    /// `t` is in milliseconds since 1970, the unit the panel's clock uses.
    struct Fetch { let t: Double; let remote: String; let path: String; let status: Int }

    private let lock = NSLock()
    private var entries: [Fetch] = []

    func add(remote: String, path: String, status: Int) {
        lock.withLock {
            entries.append(Fetch(t: Date().timeIntervalSince1970 * 1000, remote: remote, path: path, status: status))
            if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        }
    }

    func since(_ epochMilliseconds: Double) -> [Fetch] {
        lock.withLock { entries.filter { $0.t >= epochMilliseconds } }
    }
}
