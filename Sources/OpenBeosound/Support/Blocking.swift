import Foundation

/// Runs blocking work (a subprocess, disk I/O) on a dispatch queue and awaits it, so it never occupies
/// one of the few threads Swift concurrency shares between every task in the app.
enum Blocking {
    private static let queue = DispatchQueue(label: "openbeosound.blocking", qos: .userInitiated, attributes: .concurrent)

    static func run<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    static func run<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
