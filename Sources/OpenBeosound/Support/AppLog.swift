import Foundation

/// The app's diagnostic log: every line goes to a file that is emptied when it passes 1 MB. A debug
/// build also keeps the last lines in memory for the UI check.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    struct Line { let at: Date; let text: String; let kind: Kind }
    enum Kind: String { case info, good, warn, error }

    #if DEBUG
    private let lock = NSLock()
    private var lines: [Line] = []
    #endif

    func add(_ text: String, _ kind: Kind = .info) {
        let l = Line(at: Date(), text: text, kind: kind)
        #if DEBUG
        lock.withLock { lines.append(l); if lines.count > 800 { lines.removeFirst(lines.count - 800) } }
        #endif
        appendToFile(l)
    }

    /// The log file, emptied when it passes 1 MB, so "it glitched an hour ago" can still be answered
    /// after a relaunch.
    static let fileURL: URL = {
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appendingPathComponent("OpenBeosound.log")
    }()

    private func appendToFile(_ line: Line) {
        let text = "\(TimeText.logStamp(line.at))  [\(line.kind.rawValue)] \(line.text)\n"
        guard let data = text.data(using: .utf8) else { return }
        fileQueue.async {
            let url = Self.fileURL
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                if (try? handle.seekToEnd()) != nil {
                    if handle.offsetInFile > 1_000_000 {
                        try? handle.truncate(atOffset: 0)
                        try? handle.seek(toOffset: 0)
                    }
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: url)
            }
        }
    }

    private let fileQueue = DispatchQueue(label: "openbeosound.log")
    #if DEBUG
    func recent(_ n: Int = 200) -> [Line] { lock.withLock { Array(lines.suffix(n)) } }
    #endif
}
