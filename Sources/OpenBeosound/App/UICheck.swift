#if DEBUG
import AppKit
import Foundation
import SwiftUI
import WebKit

/// Debug builds only. `OBS_UI_CHECK=<folder>` runs the whole app, saves a picture of every
/// window in light and dark, drives the full panel through a scan and through every tab of a
/// speaker's card, writes `report.json` and quits.
///
/// It works without a window server, so a Mac nobody is logged in to (a build host reached over SSH)
/// can run it: AppKit never delivers "did finish launching" there, so the check delivers it itself.
/// While a check runs, every request to a speaker other than GET and HEAD is refused (see `refuse`); the
/// check only looks, it never changes a speaker. `scripts/ui-check.sh` runs it.
///
/// Pictures are drawn at two pixels per point, as on a Retina display (see `claimRetinaScale`), and
/// with every window key, as it is while someone uses it (see `claimActiveWindows`).
/// `OBS_UI_PICTURES` adds a `pictures` folder with the windows the README shows (see `scripts/ui-check.sh`).
@MainActor
enum UICheck {
    nonisolated static let isActive = ProcessInfo.processInfo.environment["OBS_UI_CHECK"] != nil
    nonisolated static let wantsPictures = ProcessInfo.processInfo.environment["OBS_UI_PICTURES"] != nil
    nonisolated static let pictureScale: CGFloat = 2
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
    /// It also turns transitions and animations off. A page nobody can see is rendered only when a
    /// picture is taken, and a transition then begins at that moment: a progress bar that reached
    /// 100 % long ago would be pictured empty.
    static let pageProbe = WKUserScript(source: """
        window.__uicheck = { errors: [] };
        addEventListener('DOMContentLoaded', () => document.head.appendChild(Object.assign(document.createElement('style'), { textContent: '*,*::before,*::after{transition:none!important;animation:none!important}' })));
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
        claimRetinaScale()
        claimActiveWindows()
        previousPanelPort = Settings.shared.panelPort
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { launched = true }
        }
        // Whatever happens (a modal alert with nobody to click it, a hung request), the check ends.
        let patience = wantsPictures ? 900 : 360   // a run takes about 3.5 minutes; the pictures also wait until the link charts are full
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(patience)) {
            FileHandle.standardError.write(Data("UI check: gave up after \(patience) s\n".utf8))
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
        let model = PairModel.shared
        await checkSpeakers(ScanModel.shared, saved: Settings.shared.speakers, record: note) {
            _ = await wait(30) { speakersOnline(model.speakers).ok }
            return speakersOnline(model.speakers)
        }
        await sleep(2)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            NSApp.appearance = NSAppearance(named: appearance)
            await sleep(1)

            let popover = await shootPopover(app, "popover-\(suffix)", in: appearance)
            if wantsPictures, let popover {
                popoverPicture(PairModel.shared.speakers, suffix, record: note) {
                    savePicture(rounded(popover, radius: 14, line: NSColor(Theme.line), appearance: appearance), "popover-\(suffix)")
                    rememberState("popover, \(suffix)")
                }
            }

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
            await shootUninstallReview("uninstall-\(suffix)")

            await checkPanel(app, suffix: suffix, scan: appearance == .aqua)
        }

        if wantsPictures, let first = pictured.first {
            // The README shows these pictures side by side, the popover in front of the panel, light beside dark.
            let changed = pictured.filter { $0.state != first.state }
            note("the speakers kept their state while the pictures were taken", changed.isEmpty,
                 changed.isEmpty ? first.state
                                 : ([first] + changed).map { "\($0.moment): \($0.state)" }.joined(separator: " | ") + " | take the pictures again")
        }

        // Let WebKit write the panel's storage before the process ends, as it would after a normal quit.
        app.panelWindow?.close()
        await sleep(3)
        finish(app)
    }

    /// The first-launch sweep, as `checkSpeakers` reads it: ScanModel in the app. The tests make their own.
    @MainActor protocol LaunchScan {
        var phase: ScanModel.Phase { get }
        var isRunning: Bool { get }
        var cidr: String { get }
        var found: [Found] { get }
        var added: [String] { get }
    }

    /// Notes the first-launch scan once it has ended or 60 s have passed, or the saved speakers when the app started
    /// no sweep at launch, then "speakers online", which `online` waits for. That step is skipped when the scan says
    /// why no speaker can come online. In a run `scan` is ScanModel.shared and `record` is `note`; a test passes its own.
    static func checkSpeakers(_ scan: some LaunchScan, saved: [String], record: (String, Bool, String) -> Void,
                              online: () async -> (ok: Bool, detail: String)) async {
        var unsaved: String?
        // Nothing else starts a sweep before this step, and a sweep never goes back to idle: one that is not idle is the
        // launch sweep, which may have ended already.
        if scan.phase != .idle {
            _ = await wait(60) { !scan.isRunning }
            let outcome = firstLaunchScan(phase: scan.phase, found: scan.found, added: scan.added)
            record("first-launch scan", outcome.ok, scan.cidr.isEmpty ? outcome.detail : "\(scan.cidr): \(outcome.detail)")
            unsaved = outcome.unsaved
        } else {
            // No sweep at launch: a speaker is saved, or one was forgotten (ScanPolicy.firstRun).
            record("saved speakers", !saved.isEmpty, saved.isEmpty
                   ? "none; a speaker was forgotten, so the app does not scan at launch | add yours in Settings › Speakers, or run with --fresh"
                   : saved.joined(separator: ", "))
        }
        if let unsaved {
            record("speakers online", true, "skipped: \(unsaved)")
            return
        }
        let answer = await online()
        record("speakers online", answer.ok, answer.detail)
    }

    /// "speakers online": whether every speaker the popover shows answers, with the state of each. Once a pass has run,
    /// the list holds every saved speaker in use, answering or not, so an empty one means none is saved.
    nonisolated static func speakersOnline(_ speakers: [PairModel.Speaker]) -> (ok: Bool, detail: String) {
        guard !speakers.isEmpty else { return (false, "no speaker saved") }
        return (speakers.allSatisfy(\.online),
                speakers.map { "\($0.name.isEmpty ? $0.base : $0.name) [\($0.base)] \($0.online ? "online" : $0.status)" }.joined(separator: "; "))
    }

    /// The "first-launch scan" step passes when the sweep finished. A first launch saves a speaker only when it finds one
    /// speaker or one stereo pair (Selection.swift), so finding several and saving none is no failure; `unsaved` then
    /// says why no speaker can come online.
    nonisolated static func firstLaunchScan(phase: ScanModel.Phase, found: [Found], added: [String]) -> (ok: Bool, detail: String, unsaved: String?) {
        guard case .finished = phase else { return (false, "did not finish (\(phase))", nil) }
        let devices = found.isEmpty ? "no speaker" : found.map { $0.api == "ok" ? $0.ip : "\($0.ip) (API not answering)" }.joined(separator: ", ")
        if !added.isEmpty { return (true, "found \(devices); saved \(added.joined(separator: ", "))", nil) }
        let speakers = found.filter { $0.api == "ok" }.count
        guard speakers > 1 else { return (true, "found \(devices); saved nothing", nil) }
        let why = "saved nothing, because it found \(speakers) speakers"
        return (true, "found \(devices); \(why)", "the first-launch scan \(why)")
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
        let appSpeakers = Settings.shared.speakersInUse.filter { !$0.contains("/proxy/") }
        note("panel has the app's speakers (\(suffix))", Set(appSpeakers).isSubset(of: Set(saved)),
             "app \(appSpeakers.joined(separator: ", ")), panel \(saved.joined(separator: ", "))")
        await shootWeb(web, "panel-\(suffix)")

        if scan {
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
        await cardTabs(app, web, suffix, secondary: false)
        await cardTabs(app, web, suffix, secondary: true)
        await foldedParts(app, web, suffix)
        await roomCompensationChart(web, suffix)
        if wantsPictures { await panelPictures(app, web, suffix) }
    }

    /// Every tab of a speaker's card, opened as a click opens it, with the window as tall as the page so
    /// that nothing is cut off; then the card is back on the tab it showed before. Once for the first
    /// speaker and once for the secondary of a pair: a secondary answers some requests differently, so
    /// its card can go wrong where the primary's does not.
    private static func cardTabs(_ app: AppDelegate, _ web: WKWebView, _ suffix: String, secondary: Bool) async {
        let step = "\(secondary ? "secondary's card tabs" : "card tabs") (\(suffix))"
        let card = secondary ? "[...speakers.values()].find(s => s.el && s.via)"
                             : "([...speakers.values()].find(s => s.el && !s.via) || [...speakers.values()].find(s => s.el))"
        func onCard(_ body: String) async -> String {
            let js = "(() => { const sp = \(card); if (!sp) return ''; \(body) })()"
            return ((try? await web.evaluateJavaScript(js)) as? String) ?? ""
        }
        let listed = await onCard("__uicheck.tab = sp.el.querySelector('[data-tab].on')?.dataset.tab || ''; return [...sp.el.querySelectorAll('[data-tab]')].map(b => b.dataset.tab).join(' ');")
        let tabs = listed.split(separator: " ").map(String.init).filter { !$0.isEmpty && $0.allSatisfy(\.isLetter) }
        guard !tabs.isEmpty else { note(step, true, secondary ? "skipped: no secondary's card" : "skipped: no speaker card"); return }
        var pictured = 0
        for tab in tabs {
            _ = await onCard("sp.el.querySelector('[data-tab=\"\(tab)\"]').click(); scrollTo(0, 0); return 'ok';")
            // The raw console opens on "GET state": that is sent, so that the picture shows an answer too.
            if tab == "raw" {
                _ = await onCard("if (sp.el.querySelector('[data-raw=\"method\"]').value === 'GET') sp.el.querySelector('[data-a=\"raw-send\"]').click(); return 'ok';")
            }
            await sleep(2.5)   // a tab reads what it shows when it is opened
            let height = ((try? await web.evaluateJavaScript("document.documentElement.scrollHeight")) as? Double) ?? 860
            resize(app.panelWindow?.window, to: NSSize(width: 1280, height: min(max(height, 860), 8000)))
            await sleep(0.7)
            let box = await onCard("const r = sp.el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].join(' ');")
                .split(separator: " ").compactMap { Double($0) }
            let picture = box.count == 4 && box[2] > 0 && box[3] > 0
                ? await snapshot(web, NSRect(x: box[0], y: box[1], width: box[2], height: box[3])) : nil
            if tab == "raw" { _ = await onCard("sp.el.querySelector('[data-out=\"raw\"]').textContent = ''; return 'ok';") }
            guard let picture else { continue }
            save(picture, "panel-\(secondary ? "secondary" : "card")-\(tab)-\(suffix)", "\(Int(box[2]))×\(Int(box[3])) pt")
            pictured += 1
        }
        _ = await onCard("sp.el.querySelector('[data-tab=\"' + (__uicheck.tab || 'sound') + '\"]')?.click(); delete __uicheck.tab; scrollTo(0, 0); return 'ok';")
        resize(app.panelWindow?.window, to: NSSize(width: 1280, height: 860))
        await sleep(1)
        note(step, pictured == tabs.count, "\(pictured) of \(tabs.count) pictured: \(tabs.joined(separator: ", "))")
    }

    /// What the panel keeps folded away until someone opens it: the Setup and Log windows, the Details of
    /// the stereo pair, the Layout menu, the pairing wizard, which opens on its first step and only reads
    /// there, and a tooltip. Each is opened, pictured and put back as it was, the saved layout included.
    private static func foldedParts(_ app: AppDelegate, _ web: WKWebView, _ suffix: String) async {
        // `shown` is what to picture: an element, or [left, top, width, height] in the page.
        let parts: [(name: String, open: String, shown: String)] = [
            ("window-setup", "const el = winEl('setup'); if (!el) return ''; keep('setup', el); setWin('setup', 'open');", "winEl('setup')"),
            ("window-log", "const el = winEl('log'); if (!el) return ''; keep('log', el); setWin('log', 'open');", "winEl('log')"),
            ("pair-details", "const el = winEl('pair'); if (!el || el.dataset.present === '0') return ''; keep('pair', el); toggleDetails(true);", "winEl('pair')"),
            ("menu-layout", "const el = document.querySelector('#layout'); if (!el) return ''; __uicheck.kept = { menu: el }; el.open = true;", "document.querySelector('header#top') || document.querySelector('#layout')"),
            // The wizard lies over the dimmed page, below the header: pictured from the top of the page to just below its box.
            ("wizard", "if (!document.querySelector('#wiz .wiz')) return ''; __uicheck.kept = { wizard: true }; openWizard();", "(r => [0, 0, innerWidth, r.bottom + 40])(document.querySelector('#wiz .wiz').getBoundingClientRect())"),
            // A tooltip: the longest one, on the state badge of the first card, as a pointer over the badge brings it up.
            ("tooltip", "const el = [...speakers.values()].find(s => s.el)?.el.querySelector('.health[data-tip]'); if (!el) return ''; __uicheck.kept = { tip: true }; const r = el.getBoundingClientRect(); el.dispatchEvent(new MouseEvent('mouseover', { bubbles: true, clientX: r.left + r.width / 2, clientY: r.bottom - 2 }));", "(r => r.width ? [Math.max(0, r.left - 300), Math.max(0, r.top - 70), r.width + 340, r.height + 100] : null)(document.querySelector('#tip.on')?.getBoundingClientRect() || {})"),
        ]
        let keep = "const keep = (id, el) => { __uicheck.kept = { id, state: el.dataset.state, details: el.dataset.details, saved: JSON.stringify(UI.get(id)) }; };"
        let back = "(() => { const k = __uicheck.kept; if (!k) return ''; delete __uicheck.kept; if (k.menu) { k.menu.open = false; return 'ok'; } if (k.wizard) { closeWizard(); return 'ok'; } if (k.tip) { document.dispatchEvent(new MouseEvent('mousedown', { bubbles: true })); return 'ok'; } const el = winEl(k.id); if (k.id === 'pair') toggleDetails(k.details === '1'); el.dataset.state = k.state; winAria(el, k.state === 'open'); UI.del(k.id); const saved = JSON.parse(k.saved); if (Object.keys(saved).length) UI.set(k.id, saved); dockRender(); scrollTo(0, 0); return 'ok'; })()"
        var pictured: [String] = []
        for part in parts {
            let opened = ((try? await web.evaluateJavaScript("(() => { \(keep) \(part.open) scrollTo(0, 0); return 'ok'; })()")) as? String) ?? ""
            guard opened == "ok" else { continue }
            await sleep(1.5)
            // The wizard reads the speakers' associations before it shows its first step.
            if part.name == "wizard" {
                for _ in 0..<20 {
                    let checking = ((try? await web.evaluateJavaScript("document.querySelector('#wizbody').textContent.includes('Checking the speakers')")) as? Bool) ?? false
                    if !checking { break }
                    await sleep(0.5)
                }
            }
            let height = ((try? await web.evaluateJavaScript("document.documentElement.scrollHeight")) as? Double) ?? 860
            resize(app.panelWindow?.window, to: NSSize(width: 1280, height: min(max(height, 860), 8000)))
            await sleep(0.7)
            let box = (((try? await web.evaluateJavaScript("(() => { const e = \(part.shown); if (!e) return ''; if (Array.isArray(e)) return e.join(' '); const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, Math.max(r.height, e.scrollHeight)].join(' '); })()")) as? String) ?? "")
                .split(separator: " ").compactMap { Double($0) }
            // The open Layout menu hangs below the header: take the room it needs with it.
            let extra: Double = part.name == "menu-layout" ? 320 : 0
            if box.count == 4, box[2] > 0, box[3] > 0,
               let picture = await snapshot(web, NSRect(x: box[0], y: box[1], width: box[2], height: box[3] + extra)) {
                save(picture, "panel-\(part.name)-\(suffix)", "\(Int(box[2]))×\(Int(box[3] + extra)) pt")
                pictured.append(part.name)
            }
            _ = try? await web.evaluateJavaScript(back)
            await sleep(0.5)
        }
        resize(app.panelWindow?.window, to: NSSize(width: 1280, height: 860))
        await sleep(1)
        note("folded parts (\(suffix))", pictured.count == parts.count, "\(pictured.count) of \(parts.count) pictured: \(pictured.joined(separator: ", "))")
    }

    /// The room compensation chart needs curves, and not every speaker reports any. Made-up ones are put
    /// into the page (they go nowhere else): the chart must draw them, draw them again when the cached
    /// drawing is from the other appearance, and keep its drawing otherwise. A picture of it is saved,
    /// then the page gets its own reading back.
    private static func roomCompensationChart(_ web: WKWebView, _ suffix: String) async {
        let step = "room compensation chart with made-up curves (\(suffix))"
        for attempt in 1...3 {
            guard let text = (try? await web.evaluateJavaScript(curvesIn)) as? String,
                  let result = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                note(step, false, "the page did not answer")
                return
            }
            if let skip = result["skip"] as? String { note(step, true, "skipped: \(skip)"); return }
            let failed = ["drawn", "colours", "redrawn", "kept"].filter { result[$0] as? Bool != true }
            let box = (result["rect"] as? [NSNumber])?.map(\.doubleValue) ?? []
            let picture = box.count == 4 && box[2] > 0 && box[3] > 0
                ? await snapshot(web, NSRect(x: box[0], y: box[1], width: box[2], height: box[3])) : nil
            // A reading from the speaker that arrived meanwhile replaces the made-up curves; the picture then shows none.
            let still = ((try? await web.evaluateJavaScript(curvesOut)) as? Bool) ?? false
            guard failed.isEmpty else { note(step, false, "not as expected: \(failed.joined(separator: ", "))"); return }
            let verdict = "drawn, drawn again after a change of appearance, kept otherwise"
            if still, let picture {
                note(step, true, verdict)
                save(picture, "panel-room-compensation-\(suffix)", "\(picture.pixelsWide)×\(picture.pixelsHigh) px")
                return
            }
            if attempt == 3 { note(step, true, "\(verdict); no picture, fresh readings kept replacing the curves") }
        }
    }

    private static let curvesIn = #"""
        (() => {
          const sp = [...speakers.values()].find(s => s.el && s.state?.soundSettings?.roomCompensation);
          if (!sp) return JSON.stringify({ skip: 'no speaker card reports room compensation' });
          const rc = sp.state.soundSettings.roomCompensation, box = sp.el.querySelector('[data-v="rcchart"]');
          const curve = gain => [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000].map((frequency, i) => ({ frequency, gain: gain(i) }));
          __uicheck.curves = { sp, rc, kept: rc.lastResult, scroll: scrollY };
          rc.lastResult = { ...(rc.lastResult || {}), timeStamp: '2026-01-01T00:00:00Z', measuredResponse: curve(i => 4 * Math.sin(i * 1.3)),
                            referenceResponse: curve(() => 0), compensation: curve(i => -4 * Math.sin(i * 1.3)) };
          const strokes = () => [...box.querySelectorAll('polyline')].map(p => p.getAttribute('stroke')).join();
          const want = ['--terra', '--muted', '--olive'].map(cssVar).join(), out = {};
          sp.rcChartKey = null; sp.paint();
          out.drawn = !box.hidden && box.querySelectorAll('polyline').length === 3;
          out.colours = strokes() === want;
          // The cache holds a drawing made in the other appearance: the next paint draws it again.
          box.querySelector('svg')?.setAttribute('data-stale', '1');
          sp.rcChartKey = String(sp.rcChartKey).replace(/(true|false)$/, v => v === 'true' ? 'false' : 'true');
          sp.paint(); out.redrawn = !box.querySelector('[data-stale]') && strokes() === want;
          // Nothing changed: the drawing stays.
          box.querySelector('svg')?.setAttribute('data-kept', '1'); sp.paint(); out.kept = !!box.querySelector('[data-kept]');
          box.scrollIntoView({ block: 'center' });
          const r = box.getBoundingClientRect(); out.rect = [r.left, r.top, r.width, r.height];
          return JSON.stringify(out);
        })()
        """#

    private static let curvesOut = #"""
        (() => {
          const k = __uicheck.curves; if (!k) return false; delete __uicheck.curves;
          const box = k.sp.el.querySelector('[data-v="rcchart"]'), mine = k.sp.state?.soundSettings?.roomCompensation === k.rc;
          const still = mine && !box.hidden && box.querySelectorAll('polyline').length === 3;
          if (mine) k.rc.lastResult = k.kept;
          k.sp.rcChartKey = null; k.sp.paint(); scrollTo(0, k.scroll);
          return still;
        })()
        """#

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
    @discardableResult
    private static func shootPopover(_ app: AppDelegate, _ name: String, in appearance: NSAppearance.Name) async -> NSBitmapImageRep? {
        guard let button = app.statusItem?.button, let host = app.popoverHost else { note(name, false, "no status item"); return nil }
        // Without a screen a popover that has opened does not close again, and a click would only try to
        // close it. It then stays open, in the appearance the app gives it.
        if !app.popover.isShown { button.performClick(nil) }
        await sleep(1.5)
        if app.popover.isShown, let window = host.view.window {
            announceKey(window)
            await sleep(0.5)
            noteAppearance(name, of: host.view, wanted: appearance, drawn: "in the popover's window")
            let rep = shoot(window, name, view: host.view)
            app.popover.performClose(nil)
            return rep
        }
        // Where the popover did not open, the view it hosts is drawn in a stand-in window, in the appearance
        // under test.
        let own = host.view.appearance
        host.view.appearance = nil
        let size = app.popover.contentSize
        let stand = StandIn(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        stand.isReleasedWhenClosed = false
        stand.appearance = NSAppearance(named: appearance)
        stand.backgroundColor = Theme.creamNS
        stand.contentView = host.view
        host.view.frame = NSRect(origin: .zero, size: size)
        stand.makeKeyAndOrderFront(nil)
        announceKey(stand)
        await sleep(1)
        noteAppearance(name, of: host.view, wanted: appearance, drawn: "in a stand-in window")
        let rep = shoot(stand, name, view: host.view)
        stand.orderOut(nil)
        stand.contentView = nil
        host.view.appearance = own
        return rep
    }

    /// Fails when a picture would show the other appearance than the one under test.
    private static func noteAppearance(_ name: String, of view: NSView, wanted: NSAppearance.Name, drawn place: String) {
        let drawn = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        note("\(name) drawn in its appearance", drawn == wanted, "\(drawn?.rawValue ?? "neither"), \(place)")
    }

    /// The removal sheet as it opens from Settings: what would go, how big it is and the commands that
    /// run after the app quits. It only reads the disk until its button is pressed, and nothing here
    /// presses it.
    private static func shootUninstallReview(_ name: String) async {
        let size = NSSize(width: 640, height: 580)
        let host = NSHostingView(rootView: UninstallSheet(uninstaller: Uninstaller.shared))
        let stand = StandIn(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        stand.isReleasedWhenClosed = false
        stand.backgroundColor = Theme.creamNS
        stand.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        stand.makeKeyAndOrderFront(nil)
        announceKey(stand)
        await Uninstaller.shared.scan()
        await sleep(1)
        shoot(stand, name, view: host)
        stand.orderOut(nil)
        stand.contentView = nil
    }

    /// Stands in for the popover's window, which is key while the popover is open.
    private final class StandIn: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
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
        announceKey(window)
    }

    @discardableResult
    private static func shoot(_ window: NSWindow?, _ name: String, view explicit: NSView? = nil) -> NSBitmapImageRep? {
        guard let view = explicit ?? window?.contentView, view.bounds.width > 0, view.bounds.height > 0 else {
            let why = window == nil ? "no window" : (explicit ?? window?.contentView).map { "view is \(Int($0.bounds.width))×\(Int($0.bounds.height))" } ?? "no content view"
            note(name, false, "nothing to draw: \(why)")
            return nil
        }
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        guard let rep = bitmap(size), let context = NSGraphicsContext(bitmapImageRep: rep) else { note(name, false, "no bitmap"); return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            (window?.backgroundColor ?? Theme.creamNS).setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        circularCapsuleBorders(view.layer)
        view.cacheDisplay(in: view.bounds, to: rep)
        fillHoles(rep)
        save(rep, name, "\(Int(size.width))×\(Int(size.height)) pt")
        return rep
    }

    /// `cacheDisplay` leaves some marks as see-through pixels where the screen shows them over what
    /// lies beneath: the tick marks of a slider come out as black at 15 % with nothing under them, and
    /// let through whatever a picture is later laid over. A window has no see-through pixels, so each
    /// one is laid over the solid pixel nearest to its left (to its right at the start of a row), which
    /// is the surface the mark was drawn on.
    private static func fillHoles(_ rep: NSBitmapImageRep) {
        guard rep.bitsPerPixel == 32, rep.samplesPerPixel == 4, !rep.isPlanar, let data = rep.bitmapData else { return }
        let straight = rep.bitmapFormat.contains(.alphaNonpremultiplied)
        let (r, g, b, a) = rep.bitmapFormat.contains(.alphaFirst) ? (1, 2, 3, 0) : (0, 1, 2, 3)
        for y in 0..<rep.pixelsHigh {
            let row = data + y * rep.bytesPerRow
            guard let first = (0..<rep.pixelsWide).first(where: { row[$0 * 4 + a] == 255 }) else { continue }
            var under = (row[first * 4 + r], row[first * 4 + g], row[first * 4 + b])
            for x in 0..<rep.pixelsWide {
                let pixel = row + x * 4
                let alpha = Int(pixel[a])
                if alpha == 255 { under = (pixel[r], pixel[g], pixel[b]); continue }
                func over(_ top: UInt8, _ below: UInt8) -> UInt8 {
                    UInt8(min(255, (straight ? Int(top) * alpha / 255 : Int(top)) + Int(below) * (255 - alpha) / 255))
                }
                pixel[r] = over(pixel[r], under.0); pixel[g] = over(pixel[g], under.1); pixel[b] = over(pixel[b], under.2)
                pixel[a] = 255
            }
        }
    }

    /// A bitmap of `size` points at `pictureScale` pixels per point.
    private static func bitmap(_ size: NSSize) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * pictureScale).rounded()),
                                   pixelsHigh: Int((size.height * pictureScale).rounded()),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        return rep
    }

    /// A Mac without a screen gives every window a scale of 1; SwiftUI and WebKit then rasterise
    /// text at one pixel per point and a larger picture is that text stretched. From here on every
    /// window of this process reports `pictureScale` instead. On a Mac with a screen the windows
    /// on it are drawn at the wrong scale while a check runs; the pictures are not.
    private static func claimRetinaScale() {
        guard let method = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.backingScaleFactor)) else { return }
        let scale: @convention(block) (NSWindow) -> CGFloat = { _ in pictureScale }
        method_setImplementation(method, imp_implementationWithBlock(scale))
    }

    /// Without a screen no window ever becomes the key window, and AppKit, SwiftUI and WebKit draw the
    /// controls of a window that is not key washed out: a tinted slider turns grey. That is not what
    /// the person using the app sees. From here on every window of this process says it is key and
    /// main and the app says it is active; `announceKey` tells whoever listens for the change.
    private static func claimActiveWindows() {
        for selector in [#selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.isMainWindow)] {
            guard let method = class_getInstanceMethod(NSWindow.self, selector) else { continue }
            let yes: @convention(block) (NSWindow) -> Bool = { _ in true }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
        if let method = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isActive)) {
            let yes: @convention(block) (NSApplication) -> Bool = { _ in true }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
    }

    private static func announceKey(_ window: NSWindow?) {
        guard let window else { return }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        // What AppKit calls on a window that becomes main and key: it updates the window's own state and posts the notifications.
        window.becomeMain()
        window.becomeKey()
    }

    /// `cacheDisplay` draws the border of a capsule with continuous corners with a stub at each end.
    /// The same border with circular corners comes out clean and differs by less than a pixel.
    private static func circularCapsuleBorders(_ layer: CALayer?) {
        guard let layer else { return }
        // A continuous corner needs about 1.53 radii of straight edge; a capsule has none to give.
        if layer.borderWidth > 0, layer.cornerCurve == .continuous,
           layer.cornerRadius * 1.53 > min(layer.bounds.width, layer.bounds.height) / 2 {
            layer.cornerCurve = .circular
        }
        layer.sublayers?.forEach { circularCapsuleBorders($0) }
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

    // — pictures for the README ————————————————————————————————————————————

    /// Notes whether the popover's picture can go into the README, and only then saves it with `save`: it needs a
    /// speaker, each shown by its name. The popover is the app's own view, so the panel's mask does not reach it: a
    /// speaker whose name is not known yet is shown by its address, a secondary by address and serial number.
    /// `record` is `note` in a run; a test passes its own.
    static func popoverPicture(_ speakers: [PairModel.Speaker], _ suffix: String, record: (String, Bool, String) -> Void,
                               save: () -> Void) {
        guard !speakers.isEmpty else {
            record("popover picture shows a speaker (\(suffix))", false,
                   "no speaker saved in the app | add yours in Settings › Speakers, then take the pictures again without --fresh")
            return
        }
        let step = "popover picture shows no address (\(suffix))"
        let bare = speakers.filter { $0.name.isEmpty || $0.name == $0.base }
        record(step, bare.isEmpty, bare.isEmpty ? "every speaker is shown by its name" : "\(bare.count) speaker(s) shown by address | take the pictures again")
        if bare.isEmpty { save() }
    }

    /// What the speakers were doing each time a picture for the README was taken. The pictures are
    /// minutes apart and shown together, so they have to agree.
    private static var pictured: [(moment: String, state: String)] = []
    private static var pagePictured: String?

    private static func rememberState(_ moment: String) {
        let state = PairModel.shared.speakers
            .map { "\($0.name.isEmpty ? "speaker" : $0.name): \($0.status), \($0.source), volume \($0.volume)\($0.muted ? ", muted" : "")" }
            .joined(separator: "; ")
        pictured.append((moment, state))
    }

    private static let pictures = folder.appendingPathComponent("pictures", isDirectory: true)

    private static func savePicture(_ rep: NSBitmapImageRep, _ name: String) {
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: pictures.appendingPathComponent("\(name).png"))
            note("picture \(name)", true, "\(rep.pixelsWide)×\(rep.pixelsHigh) px")
        } catch {
            note("picture \(name)", false, error.localizedDescription)
        }
    }

    /// The picture cut to rounded corners on a transparent ground, with a hairline around it if `line` is given.
    private static func rounded(_ source: NSBitmapImageRep, radius: CGFloat, line: NSColor? = nil, appearance: NSAppearance.Name = .aqua) -> NSBitmapImageRep {
        let size = NSSize(width: CGFloat(source.pixelsWide) / pictureScale, height: CGFloat(source.pixelsHigh) / pictureScale)
        guard let rep = bitmap(size), let context = NSGraphicsContext(bitmapImageRep: rep) else { return source }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let frame = NSRect(origin: .zero, size: size)
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
        source.draw(in: frame)
        if let line {
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                line.setStroke()
                let hairline = 1 / pictureScale
                let border = NSBezierPath(roundedRect: frame.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: radius - hairline / 2, yRadius: radius - hairline / 2)
                border.lineWidth = hairline
                border.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The panel as the README shows it: the link charts filled, identifiers masked (`pictureMask`),
    /// then the whole page, the top of it, and two of its windows cut out along their own corners.
    private static func panelPictures(_ app: AppDelegate, _ web: WKWebView, _ suffix: String) async {
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        // The scan left the focus on a button of its window, and a key window draws a ring around it.
        _ = try? await web.evaluateJavaScript("document.activeElement?.blur(); true")
        // No pair, no charts. Otherwise every chart that has samples must have its whole window of them.
        let filled = await waitJS(web, 330, "(() => { const a = [...document.querySelectorAll('.win[data-win=\"pair\"] .ax.br')].map(e => e.textContent); return !a.length || (a.some(t => /^last /.test(t)) && !a.some(t => / of /.test(t))); })()")
        note("link charts for the pictures (\(suffix))", filled, filled ? "full" : "still filling after 330 s")
        let height = ((try? await web.evaluateJavaScript("document.documentElement.scrollHeight")) as? Double) ?? 860
        resize(app.panelWindow?.window, to: NSSize(width: 1280, height: min(max(height, 1140), 8000)))
        await sleep(3)

        let leaks = ((try? await web.evaluateJavaScript("JSON.stringify(window.__uicheck.leaks ? __uicheck.leaks() : ['mask script missing'])")) as? String)
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] } ?? ["could not ask the page"]
        note("pictures hide addresses, serial numbers and what is playing (\(suffix))", leaks.isEmpty, leaks.isEmpty ? "nothing left" : leaks.joined(separator: " | "))
        try? ((try? await web.evaluateJavaScript("document.body.innerText")) as? String ?? "")
            .write(to: pictures.appendingPathComponent("panel-\(suffix).txt"), atomically: true, encoding: .utf8)
        guard leaks.isEmpty else {
            resize(app.panelWindow?.window, to: NSSize(width: 1280, height: 860))
            return
        }

        rememberState("panel, \(suffix)")
        let onPage = ((try? await web.evaluateJavaScript("[...speakers.values()].map(s => [s.name, s.state?.powerState?.value, s.state?.source?.name, s.state?.playback?.state?.value, 'volume ' + s.state?.volume?.level?.level, s.state?.volume?.muted?.muted ? 'muted' : ''].join(' ').trim()).join('; ')")) as? String) ?? "?"
        if let before = pagePictured, before != onPage {
            note("the panel shows the speakers in one state in light and dark", false, "\(before) | \(onPage) | take the pictures again")
        }
        pagePictured = pagePictured ?? onPage
        if let page = await snapshot(web, nil) { savePicture(page, "panel-\(suffix)") }
        // The README shows the scan with a speaker found in it, marked in the grid.
        let scanned = ((try? await web.evaluateJavaScript("document.querySelectorAll('#scanres .stamp:not(.other):not(.pending):not(.silent)').length")) as? Int) ?? 0
        note("scan picture shows a speaker found (\(suffix))", scanned > 0, scanned > 0 ? "\(scanned) found"
             : "the scan found no speaker that answers | take the pictures from a Mac on your speakers' subnet while they answer")
        for (name, selector) in [("panel-pair", ".win[data-win=\"pair\"]"), ("panel-scan", ".win[data-win=\"scan\"]")] where name != "panel-scan" || scanned > 0 {
            let js = "(() => { const e = document.querySelector('\(selector)'); if (!e || !e.offsetHeight) return ''; const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height, parseFloat(getComputedStyle(e).borderTopLeftRadius) || 0].join(' '); })()"
            let box = ((try? await web.evaluateJavaScript(js)) as? String ?? "").split(separator: " ").compactMap { Double($0) }
            guard box.count == 5 else { continue }
            // A snapshot starts and ends on whole points, and the window's edges can fall between them: a
            // snapshot of its box would cut off the bottom of its frame. Take the whole points around it,
            // then keep the window's own pixels.
            let frame = NSRect(x: box[0], y: box[1], width: box[2], height: box[3])
            guard let shot = await snapshot(web, frame.integral), let cut = crop(shot, to: frame, from: frame.integral.origin) else { continue }
            savePicture(rounded(cut, radius: box[4]), "\(name)-\(suffix)")
        }
        // The top of the page as it is day to day: without the results of the scan this check ran.
        _ = try? await web.evaluateJavaScript("document.querySelectorAll('.win[data-win=\"scan\"]').forEach(w => w.style.display = 'none'); true")
        await sleep(1)
        if let top = await snapshot(web, NSRect(x: 0, y: 0, width: 1280, height: 1140)) { savePicture(top, "panel-top-\(suffix)") }
        _ = try? await web.evaluateJavaScript("document.querySelectorAll('.win[data-win=\"scan\"]').forEach(w => w.style.display = ''); true")
        resize(app.panelWindow?.window, to: NSSize(width: 1280, height: 860))
    }

    private static func snapshot(_ web: WKWebView, _ rect: NSRect?) async -> NSBitmapImageRep? {
        let configuration = WKSnapshotConfiguration()
        if let rect { configuration.rect = rect }
        guard let image = try? await web.takeSnapshot(configuration: configuration),
              let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }

    /// The part of `rep` that `rect` covers, where `rep` is a snapshot of the page from `origin` on. An
    /// edge of `rect` that falls inside a pixel goes to the nearest pixel edge, where WebKit draws it.
    private static func crop(_ rep: NSBitmapImageRep, to rect: NSRect, from origin: NSPoint) -> NSBitmapImageRep? {
        let pixel = { (points: CGFloat) in (points * pictureScale).rounded() }
        let left = pixel(rect.minX - origin.x), top = pixel(rect.minY - origin.y)
        let part = CGRect(x: left, y: top, width: pixel(rect.maxX - origin.x) - left, height: pixel(rect.maxY - origin.y) - top)
        return rep.cgImage?.cropping(to: part).map { NSBitmapImageRep(cgImage: $0) }
    }

    /// Runs in the panel before its own scripts while pictures are wanted: what a speaker says it is
    /// playing (title, artist, album, station, genre) never reaches the page. A picture for the README
    /// does not show what its maker listens to; the app's own windows leave it out too (`PairModel.told`).
    static let trackHush = WKUserScript(source: #"""
        (() => {
          const parse = JSON.parse, words = ['title', 'artistName', 'albumName', 'organization', 'genre'];
          const hush = md => { if (md && typeof md === 'object') for (const k of words) if (typeof md[k] === 'string') md[k] = ''; };
          const walk = v => {
            if (!v || typeof v !== 'object') return v;
            if (v.eventType === 'WebSocketEventPlaybackMetadata') hush(v.eventData);
            for (const k of Object.keys(v)) { if (k === 'metadata') hush(v[k]); walk(v[k]); }
            return v;
          };
          JSON.parse = function (text, reviver) { return walk(parse.call(this, text, reviver)); };
        })();
        """#, injectionTime: .atDocumentStart, forMainFrameOnly: true)

    /// Runs in the panel while pictures are wanted. Whatever the page writes, the mask moves this
    /// Mac's subnet to 192.168.0.0 (an address keeps its place in the subnet) and shows serial numbers
    /// (12345601 and up), MAC addresses (02:00:00:00:00:01 and up), the Wi-Fi name ("Studio") and
    /// Bluetooth device names ("MacBook") as made-up ones. The page's own data is untouched: only
    /// text nodes change, as they are drawn.
    /// `__uicheck.leaks()` lists what still looks like an address or a serial number and every real
    /// value learned here that is still shown, in the page's text and in the fields one can see. It
    /// also reports a speaker card that still names a track.
    ///
    /// The page is also told that it is visible. A window without a screen counts as hidden, and
    /// the pair monitor of a hidden page takes one sample every five seconds instead of two a second.
    static func pictureMask() -> WKUserScript {
        var net = "null"
        if let cidr = Scanner.localCIDR(), let slash = cidr.firstIndex(of: "/") {
            let octets = cidr[..<slash].split(separator: ".").compactMap { Int($0) }
            let bits = Int(cidr[cidr.index(after: slash)...]) ?? 24
            if octets.count == 4 { net = "[\"\(octets[0]).\(octets[1]).\", \(octets[2]), \(1 << max(0, 24 - bits))]" }
        }
        return WKUserScript(source: maskSource.replacingOccurrences(of: "__NET__", with: net), injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    private static let maskSource = #"""
        (() => {
          const NET = __NET__;   // [first two octets, first third octet, number of third octets] of this Mac's subnet
          Object.defineProperty(document, 'hidden', { get: () => false, configurable: true });
          const serials = new Map(), macs = new Map(), names = new Map(), shown = new Set(['Studio', 'MacBook']);
          let learned = false;
          const alias = (map, real, make) => { if (map.has(real) || shown.has(real)) return; const s = make(map.size); map.set(real, s); shown.add(s); learned = true; };
          const serial = i => String(12345601 + i), mac = i => '02:00:00:00:00:' + String(i + 1).padStart(2, '0');
          const MAC = /\b[0-9a-f]{2}(?:[:-][0-9a-f]{2}){5}\b/gi, IP = /(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])/g;
          const quote = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
          const learn = (t, n) => {
            for (const m of t.matchAll(/(?:serial |SpeakerLink-|\/proxy\/)(\d{5,})/g)) alias(serials, m[1], serial);
            for (const m of t.matchAll(/(?:^|\s)(\d{5,}) via /g)) alias(serials, m[1], serial);
            for (const m of t.matchAll(MAC)) alias(macs, m[0], mac);
            let m;
            if ((m = /^home Wi-Fi (\S.*)$/.exec(t))) alias(names, m[1], () => 'Studio');
            if (n?.parentElement?.matches('.btlist button.ghost') && (m = /^(?:● )?(\S.*)$/.exec(t))) alias(names, m[1], () => 'MacBook');
          };
          const mask = (t, n) => {
            learn(t, n);
            if (NET) t = t.replace(new RegExp('(?<![\\d.])' + quote(NET[0]) + '(\\d{1,3})\\.(\\d{1,3})(?!\\d)', 'g'),
              (all, c, d) => c >= NET[1] && c < NET[1] + NET[2] ? `192.168.${c - NET[1]}.${d}` : all);
            for (const map of [serials, macs]) for (const [real, fake] of map) t = t.split(real).join(fake);
            for (const [real, fake] of names) t = t.replace(new RegExp('(?<![\\w-])' + quote(real) + '(?![\\w-])', 'g'), fake);
            return t;
          };
          const write = n => { const t = mask(n.nodeValue, n); if (t !== n.nodeValue) n.nodeValue = t; };
          const visit = node => {
            if (node.nodeType === Node.TEXT_NODE) return write(node);
            if (node.nodeType !== Node.ELEMENT_NODE || node.tagName === 'SCRIPT' || node.tagName === 'STYLE') return;
            const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
            for (let n; (n = walker.nextNode()); ) write(n);
          };
          const everything = () => { do { learned = false; visit(document.body); } while (learned); };
          new MutationObserver(records => {
            for (const r of records) { if (r.type === 'characterData') visit(r.target); else r.addedNodes.forEach(visit); }
            if (learned) everything();
          }).observe(document.documentElement, { subtree: true, childList: true, characterData: true });
          everything();
          (window.__uicheck ||= { errors: [] }).leaks = () => {
            const seen = e => typeof e.checkVisibility !== 'function' || e.checkVisibility({ visibilityProperty: true });
            const fields = [...document.querySelectorAll('input, textarea')].filter(seen).map(e => `${e.value} ${e.placeholder || ''}`);
            const text = [document.body.innerText, ...fields].join('\n'), found = [];
            for (const m of text.matchAll(IP)) if (!/^(192\.168\.|127\.0\.0\.1$)/.test(m[0])) found.push('address ' + m[0]);
            for (const m of text.matchAll(MAC)) if (!shown.has(m[0])) found.push('MAC ' + m[0]);
            for (const m of text.matchAll(/(?<![\d.:-])\d{7,}(?![\d.:-])/g)) if (!shown.has(m[0])) found.push('number ' + m[0]);
            for (const map of [serials, macs, names]) for (const real of map.keys()) if (text.includes(real)) found.push('still shown: ' + real);
            for (const e of document.querySelectorAll('[data-v="track"]')) if (!/^[–-]?$/.test(e.textContent.trim())) found.push('a track is named');
            return [...new Set(found)];
          };
        })();
        """#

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

extension ScanModel: UICheck.LaunchScan {}
#endif
