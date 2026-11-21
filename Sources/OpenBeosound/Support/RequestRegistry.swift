import AppKit
import Foundation

/// Every in-flight native request, so "Reset" can abort them all at once — the same guarantee
/// the web panel gives. Web-view requests cancel themselves through the loopback connection.
final class RequestRegistry: @unchecked Sendable {
    static let shared = RequestRegistry()
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var _generation = 0

    var count: Int { lock.withLock { tasks.count } }
    var generation: Int { lock.withLock { _generation } }

    func track(_ t: Task<Void, Never>) -> UUID {
        let id = UUID()
        lock.withLock { tasks[id] = t }
        return id
    }
    func done(_ id: UUID) { _ = lock.withLock { tasks.removeValue(forKey: id) } }

    /// Cancels everything and bumps the generation, so work that is already past its await
    /// can notice it was reset and refuse to write stale state into the UI.
    @discardableResult
    func cancelAll() -> Int {
        let running: [Task<Void, Never>] = lock.withLock {
            _generation += 1
            let v = Array(tasks.values); tasks.removeAll(); return v
        }
        running.forEach { $0.cancel() }
        return running.count
    }
}
