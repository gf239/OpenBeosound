import AppKit
import Foundation

/// Which test clips the speakers actually downloaded. This is the app's evidence that a test sound
/// played: the speaker fetches the file itself, so a fetch here means it really got the audio.
final class MediaLog: @unchecked Sendable {
    static let shared = MediaLog()
    struct Fetch: Codable { let t: Double; let remote: String; let path: String; let status: Int }

    private let lock = NSLock()
    private var entries: [Fetch] = []

    func add(remote: String, path: String, status: Int) {
        lock.withLock {
            entries.append(Fetch(t: Date().timeIntervalSince1970, remote: remote, path: path, status: status))
            if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        }
    }

    func since(_ epochMilliseconds: Double) -> [Fetch] {
        let cutoff = epochMilliseconds / 1000
        return lock.withLock { entries.filter { $0.t >= cutoff } }
    }
}
