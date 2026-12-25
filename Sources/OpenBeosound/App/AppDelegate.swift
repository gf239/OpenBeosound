import Combine
import AppKit
import Foundation
import SwiftUI

/// Owns the app: the two in-process listeners (panel and test sounds), the menu bar presence, and
/// the three windows (control, full panel, settings).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings.shared
    private let model = PairModel.shared
    private let scan = ScanModel.shared
    let settingsRouter = SettingsRouter()

    private var panelServer: HTTPServer?
    private var mediaServer: HTTPServer?
    private(set) var panelBridge: PanelBridge?
    private var panelPort: UInt16 = 0
    private var mediaPort: UInt16 = 0

    private(set) var statusItem: NSStatusItem?
    let popover = NSPopover()
    #if DEBUG
    private(set) var popoverHost: NSViewController?          // the popover's content, for the UI check
    #endif
    private(set) var panelWindow: PanelWindowController?
    private(set) var controlWindow: ControlWindowController?
    private(set) var settingsWindow: NSWindowController?
    private var volumeObserver: Task<Void, Never>?
    private var settingsObserver: AnyCancellable?
    private var contentObserver: AnyCancellable?
    private var appearanceObserver: NSKeyValueObservation?
    private var lastPopoverHeight: Int?
    private var rejectedMediaHost: String?
    /// The one extra sweep after the launch sweep is still to come (see retryLaunchSweepIfDue).
    private var launchRetryArmed = false

    // — launch ————————————————————————————————————————————————

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance()
        applyActivationPolicy()
        // Settings are written straight into the store; the app reacts here so a change in the
        // window takes effect at once, without a relaunch.
        settingsObserver = settings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.applyAppearance()
                self?.applyActivationPolicy()
                self?.applyMediaBase()
            }
        }
        buildMenu()
        installStatusItem()
        // @Published sends before it sets, so the popover is measured on the next turn of the run loop.
        contentObserver = Self.popoverGrows(speakers: model.$speakers, modes: model.$modes).sink { [weak self] in
            DispatchQueue.main.async { self?.remeasurePopover() }
        }

        // The listeners bind in the background so a network still coming up at login cannot hold back
        // the menu bar icon. Only what needs their ports (the media base, and a window to open at launch)
        // waits for them.
        Task { @MainActor in
            await startServers()
            applyMediaBase()
            switch settings.startMode {
            case .menuBar: break                 // the status item is the whole UI until the user asks for more
            case .control: openControlWindow()
            case .full:    showFullPanel()
            }
        }

        model.start()
        if ScanPolicy.firstRun(saved: settings.speakers, forgot: settings.forgotSpeaker) {
            // Nothing saved yet: sweep now, so macOS asks for local network access at once and a lone
            // speaker or pair is simply there the first time the user opens the app (Selection.swift).
            launchRetryArmed = true
            scan.start(cidr: settings.scanCIDR)
        }
        observeVolumeForMenuBar()

        Updater.shared.startSchedule()          // checks at once when a check is due
        AppLog.shared.add("OpenBeosound \(Version.stamp) started", .good)

        // The app is useless while macOS withholds local network access, and the system's own error
        // for it says "the Internet connection appears to be offline", so it is worth saying plainly.
        Task { @MainActor in
            // Wait long enough for the first real speaker requests to have been tried and answered;
            // warning about a permission that is actually granted is worse than not warning at all.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard LocalNetwork.shouldAnnounce() else { return }
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "OpenBeosound needs local network access"
            a.informativeText = "Your speakers are on this network, and macOS has not allowed OpenBeosound to reach them yet. Turn OpenBeosound on in System Settings › Privacy & Security › Local Network, then right-click the menu bar icon and choose Refresh now."
            a.alertStyle = .warning
            a.addButton(withTitle: "Open System Settings")
            a.addButton(withTitle: "Later")
            if a.runModal() == .alertFirstButtonReturn, let url = LocalNetwork.settingsURL {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
        volumeObserver?.cancel()
        panelServer?.stop()
        mediaServer?.stop()
    }

    /// Opening the app again, from its Dock icon or the Applications folder, with none of its windows
    /// open shows the full panel when that is the start mode, otherwise the Control window. AppKit's
    /// flag is not used: it can also count the window that holds the menu bar icon, and so be true
    /// while no window of the app is open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let open = [controlWindow?.window, panelWindow?.window, settingsWindow?.window].contains { $0?.isVisible == true }
        if !open { settings.startMode == .full ? showFullPanel() : showControlWindow() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // — listeners ————————————————————————————————————————————————

    /// Two listeners, both inside this process: one on loopback for the panel and its API calls,
    /// one on the LAN serving only the test sounds and speech clips, because the speakers fetch those themselves.
    private func startServers() async {
        // Generating the clips means running the speech synthesiser once per sentence: seconds of work
        // on a first launch, with no business delaying the menu bar icon.
        Task.detached(priority: .utility) {
            let files = MediaKit.ensureFiles()
            AppLog.shared.add("test sounds ready: \(files.count) file(s)")
        }

        // Media listener first: the native test sounds do not depend on the full panel, so a bundling
        // problem with index.html (below) must not also take down the unrelated speaker test feature.
        let media = HTTPServer(port: UInt16(settings.mediaPort), loopbackOnly: false, handler: MediaBridge())
        media.onRequest = { req, status in
            MediaLog.shared.add(remote: req.remote, method: req.method, path: req.path, status: status)
        }
        media.onFailure = { AppLog.shared.add("the test-sound listener stopped: \($0)", .error) }
        do {
            mediaPort = try await media.start()
            mediaServer = media
        } catch {
            AppLog.shared.add("the test-sound listener did not start: \(error.localizedDescription). Change the port in Settings.", .error)
        }

        guard let web = Bundle.main.resourceURL?.appendingPathComponent("web"),
              FileManager.default.fileExists(atPath: web.appendingPathComponent("index.html").path) else {
            AppLog.shared.add("the panel is missing from the app bundle (Resources/web) — the full panel will not load", .error)
            return
        }
        let bridge = PanelBridge(webRoot: web)
        bridge.mediaListenerUp = mediaServer != nil
        bridge.mediaBase = mediaBaseURL()
        panelBridge = bridge
        // The port of the last launch first, so the panel finds its saved data again (see
        // Settings.panelPort); any free port if that one is taken.
        let remembered = UInt16(settings.panelPort)
        var failure: Error?
        for port in remembered == 0 ? [0] : [remembered, 0] {
            let panel = HTTPServer(port: port, loopbackOnly: true, handler: bridge)
            panel.onFailure = { AppLog.shared.add("the panel listener stopped: \($0)", .error) }
            do {
                panelPort = try await panel.start()
            } catch {
                failure = error
                continue
            }
            bridge.auth.port = panelPort
            panelServer = panel
            if remembered == 0 {
                settings.panelPort = Int(panelPort)
            } else if panelPort != remembered {
                // The panel's data lives under the remembered port. A second copy of the app holding
                // it will be gone at the next launch, so the port stays saved; any other program may
                // hold it for good, so the panel moves and keeps its data under the new port from now on.
                let me = ProcessInfo.processInfo.processIdentifier
                let otherCopy = Bundle.main.bundleIdentifier.map { id in
                    NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != me }
                } ?? false
                if otherCopy {
                    AppLog.shared.add("panel port \(remembered) is held by another copy of the app; this copy's full panel starts without its saved speakers and layout", .warn)
                } else {
                    settings.panelPort = Int(panelPort)
                    AppLog.shared.add("panel port \(remembered) is in use by another program; the full panel moves to port \(panelPort) and starts without its saved speakers and layout", .warn)
                }
            }
            AppLog.shared.add("panel listener on 127.0.0.1:\(panelPort)", .info)
            break
        }
        if panelServer == nil {
            AppLog.shared.add("the panel listener did not start: \(failure?.localizedDescription ?? "unknown error")", .error)
        }
    }

    /// nil (not a substituted "127.0.0.1") when there is no override and no LAN address yet — a
    /// speaker on the network could never reach loopback, so callers should fail fast and say why
    /// rather than silently point the test clips at an address that will never answer.
    private func mediaBaseURL() -> String? {
        guard mediaPort != 0 else { return nil }
        var host = settings.mediaHostOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty && (host.contains("://") || host.contains(":") || host.contains(" ")) {
            // Asked for every second by the heartbeat: one line per rejected value, not per call.
            if rejectedMediaHost != host {
                rejectedMediaHost = host
                AppLog.shared.add("LAN address override “\(host)” is not a bare host or IP — using the detected address instead", .error)
            }
            host = ""
        } else {
            rejectedMediaHost = nil
        }
        if host.isEmpty {
            guard let lan = Scanner.lanIP() else { return nil }
            host = lan
        }
        return "http://\(host):\(mediaPort)/static"
    }

    /// Opens a session on the panel listener; see PanelAuth.
    private var panelURL: URL? {
        panelPort == 0 ? nil : panelBridge?.auth.sessionURL
    }

    // — menu bar ————————————————————————————————————————————————

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let icon = NSImage(named: "MenuBarIcon") ?? Bundle.main.image(forResource: "MenuBarIcon") {
                icon.isTemplate = true                       // macOS recolours it for the light and dark menu bar
                icon.size = NSSize(width: 18, height: 18)
                button.image = icon
            } else {
                button.title = "OB"
            }
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "OpenBeosound"
            button.setAccessibilityLabel("OpenBeosound")
        }
        statusItem = item

        popover.behavior = .transient
        popover.animates = true
        var view = ControlView(model: model, compact: true)
        view.onOpenFullPanel = { [weak self] in self?.popover.performClose(nil); self?.showFullPanel() }
        view.onOpenSettings = { [weak self] in self?.popover.performClose(nil); self?.showSettings() }
        let host = NSHostingController(rootView: view.tinted())
        // The content must not drive the popover's size: popoverSize() fits it to the screen.
        host.sizingOptions = []
        #if DEBUG
        popoverHost = host
        #endif
        popover.contentViewController = host
        // Left to itself a popover does not follow the app's Light or Dark setting. It is given the app's
        // appearance, also while it is open, and measured again: its segmented pickers are 2 pt taller in dark.
        appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] app, _ in
            let appearance = app.effectiveAppearance
            DispatchQueue.main.async {
                self?.popover.appearance = appearance
                self?.remeasurePopover()
            }
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let rightClick = NSApp.currentEvent?.type == .rightMouseUp
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if rightClick { showStatusMenu(sender) } else { togglePopover(sender) }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            retryLaunchSweepIfDue()
            model.refreshNow()
            popover.contentSize = popoverSize(anchoredTo: sender)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// A popover hangs below the menu bar, so its height must fit the space that is actually there:
    /// AppKit slides anything taller upward until its top disappears behind the menu bar. The natural
    /// height is measured from the content, then clamped to the screen; whatever does not fit scrolls.
    private func popoverSize(anchoredTo button: NSStatusBarButton) -> NSSize {
        let width: CGFloat = 340
        let screen = button.window?.screen ?? NSScreen.main
        let available = (screen?.visibleFrame.height ?? 800) - 24

        // Measured at the popover's width, so text that wraps there (the version line) is counted
        // with all its lines, and with the tint of the popover's content, so it measures what is shown.
        let probe = NSHostingView(rootView: ControlView(model: model, compact: true, scrolls: false).tinted())
        probe.translatesAutoresizingMaskIntoConstraints = false
        probe.widthAnchor.constraint(equalToConstant: width).isActive = true
        probe.layoutSubtreeIfNeeded()
        let measured = probe.fittingSize.height
        let natural = measured.isFinite ? max(measured, 200) : available

        let height = min(natural, available)
        if lastPopoverHeight != Int(height) {
            AppLog.shared.add("popover: content \(Int(natural)) pt, screen allows \(Int(available)) pt, showing \(Int(height)) pt")
            lastPopoverHeight = Int(height)
        }
        return NSSize(width: width, height: height)
    }

    /// Sends each time there are more speakers, or more listening modes, than before. A popover measured with
    /// the empty state, while it asks the saved speakers or a sweep runs, is far shorter than the controls
    /// that replace it, and the pass that brings the speakers reads their modes after it has shown them. A
    /// pair's secondary comes one pass after its primary: in tiles half as wide a track title takes a second line.
    nonisolated static func popoverGrows<S: Publisher, M: Publisher>(speakers: S, modes: M) -> AnyPublisher<Void, Never>
    where S.Output == [PairModel.Speaker], S.Failure == Never, M.Output == [(id: Int, name: String)], M.Failure == Never {
        func arrive<P: Publisher>(_ list: P) -> AnyPublisher<Void, Never> where P.Output: Collection, P.Failure == Never {
            list.map(\.count).scan((was: 0, now: 0)) { (was: $0.now, now: $1) }.filter { $0.now > $0.was }.map { _ in () }.eraseToAnyPublisher()
        }
        return arrive(speakers).merge(with: arrive(modes)).eraseToAnyPublisher()
    }

    /// Only while it is shown: the next opening measures it anyway.
    private func remeasurePopover() {
        guard popover.isShown, let button = statusItem?.button else { return }
        popover.contentSize = popoverSize(anchoredTo: button)
    }

    private func showStatusMenu(_ sender: NSStatusBarButton) {
        let menu = NSMenu()
        let header = NSMenuItem(title: statusMenuHeader, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        if let version = Updater.shared.offeredVersion {
            menu.addItem(withTitle: "Update to \(version)…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Control window", action: #selector(showControlWindow), keyEquivalent: "1").target = self
        menu.addItem(withTitle: "Full panel", action: #selector(showFullPanel), keyEquivalent: "2").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Refresh now", action: #selector(refreshNow), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Reset (cancel all requests)", action: #selector(resetAll), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit OpenBeosound", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
        sender.performClick(nil)          // shows the menu at the status item
        statusItem?.menu = nil            // and hands the button back to the popover for the next left click
    }

    /// The pair's name or the lead's, with "(offline)" while the lead does not answer; "No speakers" while none
    /// is saved; before the first pass, that the app is asking the saved speakers (PairModel.menuHeader).
    private var statusMenuHeader: String { model.menuHeader }

    /// The status item can carry the pair's volume, so the user can see it without opening anything.
    /// The same once-a-second loop notices a LAN address that appears after launch (Wi-Fi joining
    /// late, a login-item start before networking is up); see applyMediaBase.
    private func observeVolumeForMenuBar() {
        volumeObserver = Task { [weak self] in
            while !Task.isCancelled {
                await MainActor.run {
                    guard let self, let button = self.statusItem?.button else { return }
                    let wanted: String
                    if self.settings.showVolumeInMenuBar, let p = self.model.lead, p.online {
                        wanted = p.muted ? " muted" : " \(p.volume)"
                    } else {
                        wanted = ""
                    }
                    if button.title != wanted {                            // an unchanged title still forces a relayout
                        button.title = wanted
                        button.setAccessibilityLabel(wanted.isEmpty ? "OpenBeosound" : "OpenBeosound, volume\(wanted)")
                    }
                    self.applyMediaBase()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // — windows ————————————————————————————————————————————————

    @objc func showFullPanel() {
        guard let url = panelURL else {
            alert("The panel listener did not start", "Without it the full panel cannot load. The reason is in ~/Library/Logs/OpenBeosound.log.")
            return
        }
        // The controller outlives its window: the web view stays loaded, so reopening is instant and
        // the scan results are still there.
        if panelWindow == nil {
            panelWindow = PanelWindowController(url: url)
        }
        panelWindow?.show()
    }

    /// The Control window as the user opens it: from a menu, or by opening the app again.
    @objc func showControlWindow() {
        retryLaunchSweepIfDue()
        openControlWindow()
    }

    /// Without the extra sweep: at launch the launch sweep has only just begun.
    private func openControlWindow() {
        if controlWindow == nil {
            var view = ControlView(model: model, compact: false)
            view.onOpenFullPanel = { [weak self] in self?.showFullPanel() }
            view.onOpenSettings = { [weak self] in self?.showSettings() }
            // The hosting view gives the window SwiftUI's minimum size, and a scroll view's minimum
            // height is zero: without this frame the window could be shrunk to its title bar.
            let root = view.tinted().frame(minWidth: ControlWindowController.minimumContent.width,
                                           minHeight: ControlWindowController.minimumContent.height)
            controlWindow = ControlWindowController(content: NSHostingView(rootView: root))
        }
        controlWindow?.show()
    }

    @objc func showSettings() { openSettings(pane: nil) }
    @objc private func showAbout() { openSettings(pane: .about) }

    /// Opens Settings, on a given tab when the caller has one in mind ("Check for updates…" → Updates).
    func openSettings(pane: SettingsView.Pane?) {
        if settingsWindow == nil {
            var view = SettingsView(settings: settings, updater: Updater.shared, model: model, scan: scan, router: settingsRouter)
            view.onRescan = { [weak self] in self?.scanNetwork() }
            view.onAddSpeaker = { [weak self] base, serial in self?.addSpeaker(base, serial: serial) }
            view.onRemoveSpeaker = { [weak self] base in self?.removeSpeaker(base) }
            view.onRegenerateSounds = {
                // Off the main thread: rendering the clips with the speech synthesiser would freeze the window.
                let files = await Task.detached(priority: .userInitiated) { MediaKit.ensureFiles(force: true) }.value
                if files.isEmpty { AppLog.shared.add("no test sound could be written", .error) }
                else { AppLog.shared.add("test sounds regenerated: \(files.count) file(s)", .good) }
            }
            let host = NSHostingController(rootView: view.tinted())
            let window = NSWindow(contentViewController: host)
            window.title = "OpenBeosound — Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 600, height: 600))
            window.contentMinSize = NSSize(width: 560, height: 470)
            window.center()
            window.isReleasedWhenClosed = false
            window.collectionBehavior.insert(.moveToActiveSpace)   // as the other windows
            window.backgroundColor = Theme.creamNS
            window.titlebarAppearsTransparent = true
            settingsWindow = NSWindowController(window: window)
        }
        if let pane { settingsRouter.pane = pane }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    // — actions ————————————————————————————————————————————————

    @objc private func refreshNow() { model.refreshNow() }
    @objc private func resetAll() { model.reset() }
    @objc private func checkForUpdates() {
        openSettings(pane: .updates)
        Task { await Updater.shared.check(manual: true) }
    }

    /// Add on a scan's row passes the serial number the scan read; a speaker added by its address is asked
    /// for it when it first answers (PairModel.add), so a later scan can move it to a new address.
    private func addSpeaker(_ base: String, serial: String) {
        let clean = base.trimmingCharacters(in: .whitespaces)
        guard SpeakerAPI.validate(base: clean), model.add(clean, serial: serial) else { return }
        model.refreshNow()
    }

    private func removeSpeaker(_ base: String) {
        settings.forget(base)
        model.refreshNow()
    }

    /// Scan network in Settings. The sweep itself, its progress and what it met are the ScanModel's,
    /// which the Settings window shows; what it saves is in Selection.swift. A sweep the user starts
    /// stands in for the extra one after the launch sweep.
    private func scanNetwork() {
        launchRetryArmed = false
        scan.start(cidr: settings.scanCIDR)
    }

    /// On macOS 15 or later the launch sweep can be refused while macOS still asks for local network
    /// access, and nothing would sweep again. So the first time the popover or the Control window opens
    /// after a launch sweep that found no speaker, while still nothing is saved, the app sweeps once more.
    /// Once only, never in a loop.
    private func retryLaunchSweepIfDue() {
        guard ScanPolicy.retriesLaunchSweep(armed: launchRetryArmed, saved: settings.speakers, forgot: settings.forgotSpeaker,
                                            phase: scan.phase, found: scan.found) else { return }
        launchRetryArmed = false
        AppLog.shared.add("the scan at launch found no speaker; scanning once more")
        scan.start(cidr: settings.scanCIDR)
    }

    // — chrome ————————————————————————————————————————————————

    /// The LAN address the speakers fetch test clips from follows the override in Settings at once.
    /// The port is bound at launch and stays; the window says so next to it.
    private func applyMediaBase() {
        let base = mediaBaseURL()
        guard base != model.mediaBase else { return }
        model.mediaBase = base
        panelBridge?.mediaBase = base
        if let base { AppLog.shared.add("test sounds served on \(base)", .info) }
    }

    /// Light, Dark or System. Every theme colour is dynamic, and the full panel's own stylesheet
    /// follows prefers-color-scheme, so this one assignment restyles the native windows and the panel.
    func applyAppearance() {
        let wanted = settings.appearance.nsAppearance
        if NSApp.appearance?.name != wanted?.name { NSApp.appearance = wanted }
    }

    /// Shows or hides the Dock icon; the switch takes effect immediately, without a restart.
    func applyActivationPolicy() {
        let wanted: NSApplication.ActivationPolicy = settings.menuBarOnly ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        // AppKit does not reliably bring the menu bar/Dock icon frontmost after switching to .regular
        // until the app is activated again; switching to .accessory needs no such nudge.
        if wanted == .regular { NSApp.activate(ignoringOtherApps: true) }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.runModal()
    }

    /// A minimal main menu so the standard shortcuts (copy, paste, close, quit) work in the windows.
    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About OpenBeosound", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide OpenBeosound", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit OpenBeosound", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Control window", action: #selector(showControlWindow), keyEquivalent: "1").target = self
        window.addItem(withTitle: "Full panel", action: #selector(showFullPanel), keyEquivalent: "2").target = self
        window.addItem(.separator())
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }
}
