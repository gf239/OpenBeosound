#if DEBUG
import AppKit
import Foundation
import WebKit

/// Development builds only. `OBS_UI_CHECK=<folder>` runs the whole app, saves a picture of every
/// window in light and dark, drives the full panel through a scan, writes `report.json` and quits.
///
/// It works without a window server, so a Mac nobody is logged in to (a build host reached over SSH)
/// can run it: AppKit never delivers "did finish launching" there, so the check delivers it itself.
/// While a check runs, every request to a speaker other than GET is refused (see `refuse`); the
/// check only looks, it never changes a speaker. `scripts/ui-check.sh` runs it.
///
/// The pictures come from `cacheDisplay`, which draws a thin border on a capsule with small square
/// stubs at its left and right ends. That is the capture; SwiftUI's own renderer draws it cleanly.
@MainActor
enum UICheck {
    nonisolated static let isActive = ProcessInfo.processInfo.environment["OBS_UI_CHECK"] != nil
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OBS_UI_CHECK"] ?? "/tmp/obs-ui-check",
                            isDirectory: true)

    // — the read-only guard ————————————————————————————————————————

    private nonisolated static let refusedLock = NSLock()
    private nonisolated(unsafe) static var refusedWrites: [String] = []

    /// True when a check is running and this request would change a speaker. The caller then must
    /// not send it. Every refusal is listed in the report: a check that tried to write is a bug.
    nonisolated static func refuse(_ method: String, _ base: String, _ path: String) -> Bool {
        guard isActive, method != "GET", method != "HEAD" else { return false }
        refusedLock.withLock { refusedWrites.append("\(method) \(base) \(path)") }
        AppLog.shared.add("UI check: refused \(method) \(path) on \(base); the check is read-only", .warn)
        return true
    }

    /// Collects the page's script errors, so the report can say whether the panel ran cleanly.
    static let pageProbe = WKUserScript(source: """
        window.__uicheck = { errors: [] };
        addEventListener('error', e => __uicheck.errors.push(String(e.message) + ' @ ' + (e.filename || '') + ':' + (e.lineno || 0)));
        addEventListener('unhandledrejection', e => __uicheck.errors.push('unhandled rejection: ' + String(e.reason && (e.reason.stack || e.reason.message) || e.reason)));
        (() => { const original = console.error; console.error = (...a) => { __uicheck.errors.push('console.error: ' + a.map(String).join(' ')); original.apply(console, a); }; })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true)

    // — the run ————————————————————————————————————————————————

    private static var steps: [[String: Any]] = []
    private static var failures = 0
    private static var launched = false
    /// The panel port the previous launch used, read before this launch binds one.
    private static var previousPanelPort = 0

    static func begin(_ app: AppDelegate) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        previousPanelPort = Settings.shared.panelPort
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { launched = true }
        }
        // Whatever happens (a modal alert with nobody to click it, a hung request), the check ends.
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            FileHandle.standardError.write(Data("UI check: gave up after 240 s\n".utf8))
            exit(3)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                if !launched {
                    note("launch", true, "no window server session: delivering didFinishLaunching directly")
                    app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
                }
                Task { @MainActor in await run(app) }
            }
        }
    }

    private static func run(_ app: AppDelegate) async {
        note("version", true, Version.stamp)

        // The listeners, then the speakers: a first launch sweeps the network on its own.
        let listening = await wait(15) { app.panelBridge?.auth.sessionURL != nil }
        note("panel listener", listening, app.panelBridge?.auth.sessionURL.map { "127.0.0.1:\($0.port ?? 0)" } ?? "did not start")
        let port = app.panelBridge?.auth.port ?? 0
        if previousPanelPort != 0 {
            // The panel's saved data belongs to its origin, port included.
            note("panel port kept from the last launch", Int(port) == previousPanelPort, "was \(previousPanelPort), now \(port)")
        }
        let scan = ScanModel.shared
        if Settings.shared.speakers.isEmpty || scan.phase == .sweeping || scan.phase == .identifying {
            let finished = await wait(60) { scan.phase != .sweeping && scan.phase != .identifying && scan.phase != .idle }
            note("first-launch scan", finished && !scan.added.isEmpty,
                 "\(scan.cidr): \(scan.found.count) found, added \(scan.added.joined(separator: ", "))")
        } else {
            note("saved speakers", true, Settings.shared.speakers.joined(separator: ", "))
        }
        let model = PairModel.shared
        let online = await wait(30) { !model.speakers.isEmpty && model.speakers.allSatisfy(\.online) }
        note("speakers online", online, model.speakers.map { "\($0.name.isEmpty ? $0.base : $0.name) [\($0.base)] \($0.online ? "online" : $0.status)" }.joined(separator: "; "))
        await sleep(2)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            NSApp.appearance = NSAppearance(named: appearance)
            await sleep(1)

            await shootPopover(app, "popover-\(suffix)")

            app.showControlWindow()
            resize(app.controlWindow?.window, to: NSSize(width: 380, height: 860))
            await sleep(1.5)
            shoot(app.controlWindow?.window, "control-\(suffix)")
            if let min = app.controlWindow?.window?.contentMinSize {
                note("control window minimum size (\(suffix))", min.width >= 360 && min.height >= 420, "\(Int(min.width))×\(Int(min.height)) pt")
            }

            for pane in SettingsView.Pane.allCases {
                app.openSettings(pane: pane)
                resize(app.settingsWindow?.window, to: NSSize(width: 600, height: 600))
                await sleep(1)
                shoot(app.settingsWindow?.window, "settings-\(pane.rawValue)-\(suffix)")
            }
            if let min = app.settingsWindow?.window?.contentMinSize {
                note("settings window minimum size (\(suffix))", min.width >= 560 && min.height >= 470, "\(Int(min.width))×\(Int(min.height)) pt")
            }
            app.settingsWindow?.close()

            await checkPanel(app, suffix: suffix, scan: appearance == .aqua)
        }

        // Let WebKit write the panel's storage before the process ends, as it would after a normal quit.
        app.panelWindow?.close()
        await sleep(3)
        finish(app)
    }

    // — the full panel ———————————————————————————————————————————————

    private static func checkPanel(_ app: AppDelegate, suffix: String, scan: Bool) async {
        app.showFullPanel()
        resize(app.panelWindow?.window, to: NSSize(width: 1280, height: 860))
        guard let web = app.panelWindow?.webView else {
            note("panel \(suffix)", false, "no web view")
            return
        }
        let loaded = await wait(20) { !web.isLoading && web.url?.path == "/" }
        note("panel loads (\(suffix))", loaded, "url path \(web.url?.path ?? "none")")
        guard loaded else { return }
        await sleep(6)
        let saved = await panelSummary(web, "panel-\(suffix)")
        let appSpeakers = Settings.shared.speakers.filter { !$0.contains("/proxy/") }
        note("panel has the app's speakers (\(suffix))", Set(appSpeakers).isSubset(of: Set(saved)),
             "app \(appSpeakers.joined(separator: ", ")), panel \(saved.joined(separator: ", "))")
        await shootWeb(web, "panel-\(suffix)")

        guard scan else { return }
        // The panel's own sweep, then "Add" on everything it found: only GETs reach the speakers.
        _ = try? await web.evaluateJavaScript("document.querySelector('#scan').click(); true")
        await sleep(1)
        let swept = await waitJS(web, 60, "!document.querySelector('#scan').disabled")
        let found = (try? await web.evaluateJavaScript("[...document.querySelectorAll('#scanres button')].filter(b => !b.disabled && b.textContent === 'Add').map(b => { b.click(); return 1; }).length")) as? Int ?? -1
        note("panel scan", swept, "pressed Add on \(found) speaker(s)")
        await sleep(10)
        await panelSummary(web, "panel-after-scan")
        await shootWeb(web, "panel-after-scan")
    }

    /// Records the page's state and script errors; returns the speakers the panel has saved.
    @discardableResult
    private static func panelSummary(_ web: WKWebView, _ name: String) async -> [String] {
        let js = """
            JSON.stringify({
              path: location.pathname, title: document.title,
              errors: (window.__uicheck || { errors: ['probe missing'] }).errors,
              saved: JSON.parse(localStorage.getItem('openbeosound.bases') || '[]'),
              text: document.body.innerText.replace(/\\s+\\n/g, '\\n').slice(0, 4000)
            })
            """
        guard let json = try? await web.evaluateJavaScript(js) as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            note(name, false, "could not read the page")
            return []
        }
        let errors = object["errors"] as? [String] ?? []
        note("\(name) script errors", errors.isEmpty, errors.isEmpty ? "none" : errors.joined(separator: " | "))
        try? (object["text"] as? String ?? "").write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        steps.append(["step": "\(name) state", "saved": object["saved"] ?? [], "title": object["title"] ?? ""])
        return object["saved"] as? [String] ?? []
    }

    // — pictures ———————————————————————————————————————————————————

    /// The popover as the user gets it: a click on the menu bar item, which sizes it from its content.
    /// Without a screen AppKit has nowhere to show it, so its content is then drawn in a window of
    /// the size the app chose.
    private static func shootPopover(_ app: AppDelegate, _ name: String) async {
        guard let button = app.statusItem?.button, let host = app.popoverHost else { note(name, false, "no status item"); return }
        button.performClick(nil)
        await sleep(1.5)
        if app.popover.isShown, let window = host.view.window {
            shoot(window, name, view: host.view)
            app.popover.performClose(nil)
            return
        }
        let size = app.popover.contentSize
        let stand = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        stand.backgroundColor = Theme.creamNS
        stand.contentView = host.view
        host.view.frame = NSRect(origin: .zero, size: size)
        await sleep(1)
        shoot(stand, name, view: host.view)
        stand.contentView = nil
    }

    /// Without a screen AppKit holds a window to its minimum height; give it the size it has on a
    /// typical display instead. The window's own minimum is put back afterwards.
    private static func resize(_ window: NSWindow?, to size: NSSize) {
        guard let window else { return }
        let minimum = window.contentMinSize
        window.contentMinSize = size
        window.setContentSize(size)
        window.contentMinSize = minimum
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private static func shoot(_ window: NSWindow?, _ name: String, view explicit: NSView? = nil) {
        guard let view = explicit ?? window?.contentView, view.bounds.width > 0, view.bounds.height > 0 else {
            let why = window == nil ? "no window" : (explicit ?? window?.contentView).map { "view is \(Int($0.bounds.width))×\(Int($0.bounds.height))" } ?? "no content view"
            note(name, false, "nothing to draw: \(why)")
            return
        }
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { note(name, false, "no bitmap"); return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            (window?.backgroundColor ?? Theme.creamNS).setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: rep)
        save(rep, name, "\(Int(size.width))×\(Int(size.height)) pt")
    }

    private static func shootWeb(_ web: WKWebView, _ name: String) async {
        guard let image = try? await web.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            note(name, false, "web view snapshot failed")
            return
        }
        save(rep, name, "\(Int(image.size.width))×\(Int(image.size.height)) pt")
    }

    private static func save(_ rep: NSBitmapImageRep, _ name: String, _ detail: String) {
        let url = folder.appendingPathComponent("\(name).png")
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            note(name, true, detail)
        } catch {
            note(name, false, error.localizedDescription)
        }
    }

    // — bookkeeping ———————————————————————————————————————————————————

    private static func note(_ step: String, _ ok: Bool, _ detail: String) {
        if !ok { failures += 1 }
        steps.append(["step": step, "ok": ok, "detail": detail])
        FileHandle.standardError.write(Data("UI check: \(ok ? "ok  " : "FAIL") \(step): \(detail)\n".utf8))
    }

    private static func finish(_ app: AppDelegate) {
        let refused = refusedLock.withLock { refusedWrites }
        if !refused.isEmpty { failures += 1 }
        let report: [String: Any] = [
            "version": Version.stamp,
            "failures": failures,
            "refused_writes": refused,
            "steps": steps,
            "log": AppLog.shared.recent(400).map { "\(TimeText.logStamp($0.at)) [\($0.kind.rawValue)] \($0.text)" },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("report.json"))
        }
        FileHandle.standardError.write(Data("UI check: \(failures) failure(s), \(refused.count) refused write(s); report in \(folder.path)\n".utf8))
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        exit(failures == 0 ? 0 : 1)
    }

    private static func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            await sleep(0.25)
        }
        return condition()
    }

    private static func waitJS(_ web: WKWebView, _ seconds: Double, _ expression: String) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if (try? await web.evaluateJavaScript(expression)) as? Bool == true { return true }
            await sleep(0.5)
        }
        return false
    }
}
#endif
