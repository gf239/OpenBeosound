import AppKit
import Foundation

/// A short in-memory diagnostic log, shown in the app's log window and in the panel.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    struct Line: Identifiable { let id = UUID(); let at: Date; let text: String; let kind: Kind }
    enum Kind: String { case info, good, warn, error }

    private let lock = NSLock()
    private var lines: [Line] = []
    var onAppend: ((Line) -> Void)?

    func add(_ text: String, _ kind: Kind = .info) {
        let l = Line(at: Date(), text: text, kind: kind)
        lock.withLock { lines.append(l); if lines.count > 800 { lines.removeFirst(lines.count - 800) } }
        onAppend?(l)
        appendToFile(l)
    }

    /// A rolling file, because "it glitched an hour ago" is otherwise unanswerable: the in-memory log
    /// dies with the process. Kept small and truncated when it grows past a megabyte.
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
    func recent(_ n: Int = 200) -> [Line] { lock.withLock { Array(lines.suffix(n)) } }
}

extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
