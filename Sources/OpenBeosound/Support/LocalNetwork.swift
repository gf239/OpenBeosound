import Foundation

/// macOS asks the user before an app may talk to devices on the local network. Until that is granted
/// every speaker request fails as "the Internet connection appears to be offline", which is a
/// misleading thing to show, so the app names the real cause and points at the switch.
enum LocalNetwork {
    private static let lock = NSLock()
    private static var blocked = false
    private static var everWorked = false
    private static var announced = false
    private static var sweepDenied = false

    static let explanation = "macOS is blocking local network access for OpenBeosound. Allow it in System Settings › Privacy & Security › Local Network, then try again."

    /// The System Settings pane that holds the switch.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")

    static var isBlocked: Bool { lock.withLock { blocked && !everWorked } }

    /// Called when a speaker request fails the way a withheld permission makes it fail. On its own
    /// this proves nothing: the first request after launch fails this way while macOS decides.
    static func markBlocked() {
        lock.withLock { blocked = true }
    }

    /// Around each network scan. macOS names the withheld permission as the reason why a connection cannot start.
    /// Kept apart from markBlocked(): at a first launch macOS may still be asking, and an alert from the app would
    /// cover its question. The scan's result says it instead.
    static func sweepStarted() { lock.withLock { sweepDenied = false } }
    static func markSweepDenied() { lock.withLock { sweepDenied = true } }
    static var sweepWasDenied: Bool { lock.withLock { sweepDenied && !everWorked } }

    /// Called whenever a speaker actually answers. That settles it: the permission is in place, and
    /// no warning should ever be shown for this session.
    static func markWorking() {
        let recovered = lock.withLock { () -> Bool in
            let wasBlocked = blocked && !everWorked
            everWorked = true
            blocked = false
            return wasBlocked
        }
        if recovered { AppLog.shared.add("local network access is working", .good) }
    }

    /// True only when an attempt failed the blocked way and nothing has ever succeeded.
    /// Asked once, a few seconds after launch, so that a success after an early failure still prevents the warning.
    static func shouldAnnounce() -> Bool {
        lock.withLock {
            guard blocked, !everWorked, !announced else { return false }
            announced = true
            return true
        }
    }
}
