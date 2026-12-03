import AppKit
import Combine
import Foundation
import ServiceManagement

/// Where Settings keeps its values: UserDefaults in the app. The tests keep theirs in memory.
protocol SettingsStore: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: SettingsStore {}

/// Everything the user can configure, stored in UserDefaults. One instance, `Settings.shared`.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d: SettingsStore

    init(store: SettingsStore = UserDefaults.standard) { d = store }

    private func get<T>(_ key: String, _ fallback: T) -> T { (d.object(forKey: key) as? T) ?? fallback }
    private func set<T>(_ key: String, _ value: T) { d.set(value, forKey: key); objectWillChange.send() }

    // — speakers ————————————————————————————————————————————————
    /// Saved speaker bases: an IP ("192.168.1.20") or a proxied secondary ("192.168.1.20/proxy/12345678").
    /// The address a pair's secondary had before it paired stays here, set aside while the pair lasts, until a
    /// scan finds another speaker there.
    var speakers: [String] {
        get { get("speakers", [String]()) }
        set { set("speakers", newValue) }
    }
    /// Saved addresses set aside, each with the primary that set it aside: the address a pair's secondary
    /// had on the Wi-Fi before it paired (Selection.setAside). Kept across launches, so a launch does not
    /// show it while the pair lasts.
    var setAside: [String: String] {
        get { get("setAside", [String: String]()) }
        set { set("setAside", newValue) }
    }
    /// The saved speakers without those set aside: the popover shows these, Settings › Speakers lists them
    /// and the full panel starts from them.
    var speakersInUse: [String] { Selection.inUse(speakers, setAside: setAside) }
    /// ip → serial, as a scan or Add recorded it, or as a saved speaker gave it when it answered without one.
    /// Settings shows it; a rescan uses it to recognise a speaker whose address changed.
    var serials: [String: String] {
        get { get("serials", [String: String]()) }
        set { set("serials", newValue) }
    }
    var scanCIDR: String {            // empty = the Mac's own subnet
        get { get("scanCIDR", "") }
        set { set("scanCIDR", newValue) }
    }
    /// True once a saved speaker was forgotten. From then on the app does not sweep at launch and no sweep
    /// saves a speaker on its own, so a forgotten speaker comes back only through Add (see Selection.swift).
    var forgotSpeaker: Bool {
        get { get("forgotSpeaker", false) }
        set { set("forgotSpeaker", newValue) }
    }

    /// Forget in Settings › Speakers: the address, the serial recorded for it (a re-added address must not
    /// show the old device's) and the fact that a speaker was forgotten.
    func forget(_ base: String) {
        serials[base] = nil
        speakers.removeAll { $0 == base }
        forgotSpeaker = true
    }

    /// Add in Settings › Speakers: an address, with the serial number a scan read for it ("" for none), so a
    /// later scan can move the speaker. A set-aside address is used again. The serial number recorded for it
    /// is the secondary's, so it gives way to the scan's, or is cleared and the speaker that answers there is
    /// asked for its own. False when the address is in use already.
    @discardableResult
    func add(_ base: String, serial: String = "") -> Bool {
        guard !speakersInUse.contains(base) else { return false }
        if setAside[base] != nil {
            setAside[base] = nil
            serials[base] = nil
        }
        if !serial.isEmpty { serials[base] = serial }
        if !speakers.contains(base) { speakers.append(base) }
        return true
    }

    // — launch and windows —————————————————————————————————————————
    enum StartMode: String, CaseIterable, Identifiable {
        case menuBar, control, full
        var id: String { rawValue }
        var label: String {
            switch self {
            case .menuBar: return "Menu bar only"
            case .control: return "Control window"
            case .full:    return "Full panel"
            }
        }
    }
    var startMode: StartMode {
        get { StartMode(rawValue: get("startMode", StartMode.menuBar.rawValue)) ?? .menuBar }
        set { set("startMode", newValue.rawValue) }
    }
    /// Menu-bar-only: no Dock icon, no app switcher entry (NSApplication.ActivationPolicy.accessory).
    var menuBarOnly: Bool {
        get { get("menuBarOnly", true) }
        set { set("menuBarOnly", newValue) }
    }
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        /// nil = follow macOS.
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light:  return NSAppearance(named: .aqua)
            case .dark:   return NSAppearance(named: .darkAqua)
            }
        }
    }
    var appearance: Appearance {
        get { Appearance(rawValue: get("appearance", Appearance.system.rawValue)) ?? .system }
        set { set("appearance", newValue.rawValue) }
    }
    /// Times in the app and the full panel: local by default. Read by `TimeText` (and by the panel via /info).
    var showTimesInUTC: Bool {
        get { get("showTimesInUTC", false) }
        set { set("showTimesInUTC", newValue) }
    }
    /// Show the pair's volume next to the menu bar icon.
    var showVolumeInMenuBar: Bool {
        get { get("showVolumeInMenuBar", true) }
        set { set("showVolumeInMenuBar", newValue) }
    }

    // — polling ————————————————————————————————————————————————
    // Getters clamp too, not just setters: a value edited by hand in the plist must never reach
    // call sites that convert it to UInt64/UInt16 — those trap on negative or out-of-range input.
    var healthIntervalSeconds: Double {
        get { max(1, min(60, get("healthIntervalSeconds", 5.0))) }
        set { set("healthIntervalSeconds", max(1, min(60, newValue))) }
    }
    var requestTimeoutSeconds: Double {
        get { max(2, min(120, get("requestTimeoutSeconds", 15.0))) }
        set { set("requestTimeoutSeconds", max(2, min(120, newValue))) }
    }

    /// Port of the panel listener at the last launch. The panel keeps its saved speakers and layout in
    /// the web view's storage, which belongs to the page's origin, port included: a new port each
    /// launch would start the panel from nothing. 0 = none yet.
    var panelPort: Int {
        get { max(0, min(65535, get("panelPort", 0))) }
        set { set("panelPort", max(0, min(65535, newValue))) }
    }

    // — test sounds ————————————————————————————————————————————
    /// LAN port the speakers download test clips from. 0 = pick any free port at launch.
    var mediaPort: Int {
        get { max(0, min(65535, get("mediaPort", 8790))) }
        set { set("mediaPort", max(0, min(65535, newValue))) }
    }
    /// Override the Mac's LAN address used in the URLs handed to speakers (empty = detect).
    var mediaHostOverride: String {
        get { get("mediaHostOverride", "") }
        set { set("mediaHostOverride", newValue) }
    }
    var testVolume: Int {
        get { max(0, min(100, get("testVolume", 50))) }
        set { set("testVolume", max(0, min(100, newValue))) }
    }
    var speechVoice: String {
        get { get("speechVoice", "Samantha") }
        set { set("speechVoice", newValue) }
    }

    // — updates ————————————————————————————————————————————————
    enum UpdateCheck: String, CaseIterable, Identifiable {
        case never, daily, weekly
        var id: String { rawValue }
        var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        var seconds: TimeInterval? {
            switch self {
            case .never:  return nil
            case .daily:  return 86_400
            case .weekly: return 604_800
            }
        }
    }
    var updateCheck: UpdateCheck {
        get { UpdateCheck(rawValue: get("updateCheck", UpdateCheck.never.rawValue)) ?? .never }
        set { set("updateCheck", newValue.rawValue) }
    }
    var lastUpdateCheck: Date? {
        get { d.object(forKey: "lastUpdateCheck") as? Date }
        set {
            if let newValue { d.set(newValue, forKey: "lastUpdateCheck") } else { d.removeObject(forKey: "lastUpdateCheck") }
            objectWillChange.send()
        }
    }
    /// The release the last successful check found and the feed that named it. After a relaunch, a build with
    /// that feed names it while it is newer than the build (`Updater.found`): in the Updates pane, and in the
    /// menu if it fits this Mac. Nil before such a check.
    var foundUpdate: FoundUpdate? {
        get {
            guard let o = d.object(forKey: "foundUpdate") as? [String: Any], let version = o["version"] as? String,
                  let build = o["build"] as? Int, let feed = o["feed"] as? String else { return nil }
            return FoundUpdate(version: version, build: build, minimumSystemVersion: o["minimumSystemVersion"] as? String,
                               feed: feed)
        }
        set {
            if let newValue {
                var o: [String: Any] = ["version": newValue.version, "build": newValue.build, "feed": newValue.feed]
                o["minimumSystemVersion"] = newValue.minimumSystemVersion
                d.set(o, forKey: "foundUpdate")
            } else { d.removeObject(forKey: "foundUpdate") }
            objectWillChange.send()
        }
    }

    // — start at login ————————————————————————————————————————————
    /// Read from the system each time rather than kept in a stored flag, so the switch can follow a change the
    /// user makes in System Settings. A synchronous XPC call.
    var loginItemStatus: SMAppService.Status { SMAppService.mainApp.status }

    /// Whether the login item is registered, so that there is something to unregister. An item that waits for
    /// the user's approval in System Settings is registered too: before the user allows it, and after the user
    /// revokes consent there.
    nonisolated static func loginItemRegistered(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    /// Where System Settings lists the login items. macOS 15 renamed the pane.
    nonisolated static var loginItemsPane: String {
        if #available(macOS 15, *) { return "System Settings › General › Login Items & Extensions" }
        return "System Settings › General › Login Items"
    }

    /// Registers or unregisters the login item. Returns nil on success, or a message to show the user.
    func setStartAtLogin(_ on: Bool) -> String? {
        do {
            if on {
                if SMAppService.mainApp.status == .enabled { return nil }
                try SMAppService.mainApp.register()
                // register() does not throw when macOS holds the item pending approval — it returns
                // normally with status == .requiresApproval, so that case must be checked explicitly
                // or the toggle silently snaps back off with no explanation next time it re-reads status.
                if SMAppService.mainApp.status == .requiresApproval {
                    objectWillChange.send()
                    return "macOS needs your approval: open \(Self.loginItemsPane) and allow OpenBeosound."
                }
            } else {
                // unregister() fails on an item that is not registered, and there is nothing to do then.
                if !Self.loginItemRegistered(SMAppService.mainApp.status) { return nil }
                try SMAppService.mainApp.unregister()
            }
            objectWillChange.send()
            return nil
        } catch {
            objectWillChange.send()
            let s = SMAppService.mainApp.status
            if on && s == .requiresApproval {      // switching it off needs no approval
                return "macOS needs your approval: open \(Self.loginItemsPane) and allow OpenBeosound."
            }
            return "Could not \(on ? "enable" : "disable") start at login: \(error.localizedDescription)"
        }
    }
}

/// The handful of preferences that background code reads directly. Settings itself is main-actor
/// isolated because it drives SwiftUI; an HTTP handler answering on a network queue must not have to
/// hop actors to learn which voice to use.
enum Prefs {
    static var speechVoice: String { UserDefaults.standard.string(forKey: "speechVoice") ?? "Samantha" }
    static var testVolume: Int {
        let d = UserDefaults.standard
        return d.object(forKey: "testVolume") == nil ? 50 : max(0, min(100, d.integer(forKey: "testVolume")))
    }
}
