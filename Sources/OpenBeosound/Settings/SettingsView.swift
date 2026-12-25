import AppKit
import Foundation
import ServiceManagement
import SwiftUI

/// Which tab the Settings window shows. It lives outside the view so the app can open a tab from a
/// menu after the window already exists: checking for updates from a menu lands on Updates.
@MainActor
final class SettingsRouter: ObservableObject {
    @Published var pane: SettingsView.Pane = .speakers
}

/// The settings window's content. Hosted in a plain NSWindow by the app, so there is no Settings scene here.
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var updater: Updater
    @ObservedObject var model: PairModel
    @ObservedObject var scan: ScanModel
    @ObservedObject var router: SettingsRouter
    var onRescan: (() -> Void)?
    /// Add: an address, and the serial number a scan read for it ("" for none).
    var onAddSpeaker: ((_ base: String, _ serial: String) -> Void)?
    var onRemoveSpeaker: ((String) -> Void)?
    /// Runs off the main thread; the button reads "Regenerating…" until it returns.
    var onRegenerateSounds: (() async -> Void)?
    /// Read fresh on every body evaluation (getifaddrs and a UDP socket that is connected but sends
    /// nothing, so no network traffic) rather than captured once when the window is built, so it still
    /// matches reality after the network changes while Settings stays open across a whole session.
    private var detectedLANIP: String { Scanner.lanIP() ?? "" }
    private var detectedCIDR: String { Scanner.localCIDR() ?? "" }

    enum Pane: String, CaseIterable, Identifiable {
        case speakers, general, sound, behaviour, updates, about
        var id: String { rawValue }
        var label: String {
            switch self {
            case .speakers: return "Speakers"
            case .general: return "General"
            case .sound: return "Sound tests"
            case .behaviour: return "Behaviour"
            case .updates: return "Updates"
            case .about: return "About"
            }
        }
    }

    init(settings: Settings, updater: Updater, model: PairModel, scan: ScanModel, router: SettingsRouter) {
        _settings = ObservedObject(wrappedValue: settings)
        _updater = ObservedObject(wrappedValue: updater)
        _model = ObservedObject(wrappedValue: model)
        _scan = ObservedObject(wrappedValue: scan)
        _router = ObservedObject(wrappedValue: router)
    }
    @ViewState private var newSpeaker = ""
    @ViewState private var speakerError: String?
    @ViewState private var voices: [String] = []
    @ViewState private var voicesRequested = false
    @ViewState private var loginError: String?
    @ViewState private var loginStatus = SMAppService.Status.notRegistered   // cached: reading it is a synchronous XPC call
    @ViewState private var regenerating = false
    @ViewState private var voicesLoaded = false
    @ViewState private var showUninstall = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $router.pane) {
                ForEach(Pane.allCases) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .segmentedTint()
            .padding(12)
            Divider().overlay(Theme.line)
            ScrollView {
                content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 470, idealHeight: 600)
        .background(Theme.cream)
        .onAppear {
            readLoginItem()
            loadVoices()
        }
        // The login item can change in System Settings while this window stays open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            readLoginItem()
        }
    }

    /// Reads the login item's status again. A message about the login item was written for the status it had then,
    /// so it goes once the status has changed: the request for approval goes once the user has allowed the item.
    private func readLoginItem() {
        let status = settings.loginItemStatus
        if status != loginStatus { loginError = nil }
        loginStatus = status
    }

    /// `say -v ?` takes a moment, so it runs off the main thread: the window must open at once.
    private func loadVoices() {
        guard !voicesRequested else { return }
        voicesRequested = true
        Task.detached(priority: .userInitiated) {
            let list = MediaKit.voices()
            await MainActor.run { voices = list; voicesLoaded = true }
        }
    }

    @ViewBuilder private var content: some View {
        switch router.pane {
        case .speakers: speakersPane
        case .general: generalPane
        case .sound: soundPane
        case .behaviour: behaviourPane
        case .updates: updatesPane
        case .about: aboutPane
        }
    }

    // — speakers ————————————————————————————————————————————————

    private var speakersPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Saved speakers")
                    if settings.speakersInUse.isEmpty && discovered.isEmpty {
                        note("None yet. Add an address below, or scan the network.")
                    }
                    ForEach(settings.speakersInUse, id: \.self) { base in speakerRow(base, removable: true) }
                    ForEach(discovered, id: \.base) { s in speakerRow(s.base, removable: false) }
                    if !discovered.isEmpty {
                        note("The secondary of a stereo pair leaves the Wi-Fi and is reached through its primary. An address saved for it before it paired is kept until a scan finds another speaker there, and used again once the pair is undone or its primary is forgotten.")
                    }
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Add by address")
                    HStack(spacing: 8) {
                        TextField("", text: $newSpeaker)
                            .fieldHint("192.168.1.20", shown: newSpeaker.isEmpty)
                            .textFieldTint()
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.mono(12))
                            .frame(maxWidth: 260)
                            .accessibilityLabel("Speaker address")
                            .onSubmit(addSpeaker)
                        Button("Add", action: addSpeaker)
                    }
                    if let message = speakerError {
                        Text(message).font(Theme.body(11)).foregroundStyle(Theme.err)
                    } else {
                        note("An IP, or an IP with a proxy path: 192.168.1.20/proxy/12345678.")
                    }
                }
            }
            scanCard
        }
    }

    /// Speakers the model reaches through a primary's proxy: not saved, but real, so they are listed.
    private var discovered: [PairModel.Speaker] {
        model.speakers.filter { $0.base.contains("/proxy/") && !settings.speakers.contains($0.base) }
    }

    private func speakerRow(_ base: String, removable: Bool) -> some View {
        let live = model.speakers.first { $0.base == base }
        let title = live.map { $0.name.isEmpty ? base : $0.name } ?? base
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(Theme.body(12, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let live {
                        Text(live.status).font(Theme.mono(10)).foregroundStyle(Theme.statusColor(live.status))
                        if let role = roleText(live) { tag(role, Theme.muted) }   // a role, not a state: no green
                    }
                }
                if title != base {          // a speaker not yet named is its address, once is enough
                    Text(base).font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
                if let serial = serial(for: base) {
                    Text("serial \(serial)").font(Theme.body(10)).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 8)
            if removable {
                Button("Forget") { removeSpeaker(base) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.err)
            } else {
                tag("via primary", Theme.muted)
            }
        }
        .padding(.vertical, 3)
    }

    private func roleText(_ s: PairModel.Speaker) -> String? {
        let role: String
        switch s.role {
        case .primary: role = "PRIMARY"
        case .secondary: role = "SECONDARY"
        case .standalone: return nil
        }
        switch s.side {
        case .left: return role + " · LEFT"
        case .right: return role + " · RIGHT"
        case .unknown: return role
        }
    }

    /// A proxied base carries its serial in the address; a saved IP has the one the scan recorded.
    private func serial(for base: String) -> String? {
        if let marker = base.range(of: "/proxy/") { return String(base[marker.upperBound...]) }
        return settings.serials[base]
    }

    // — network scan ————————————————————————————————————————————————

    private var scanCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                heading("Network scan")
                HStack(spacing: 8) {
                    TextField("", text: $settings.scanCIDR)
                        .fieldHint(detectedCIDR.isEmpty ? "detected automatically" : detectedCIDR, shown: settings.scanCIDR.isEmpty)
                        .textFieldTint()
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.mono(12))
                        .frame(maxWidth: 200)
                        .accessibilityLabel("Subnet to scan")
                        .disabled(scan.isRunning)
                    if scan.isRunning {
                        Button("Stop") { scan.cancel() }
                    } else {
                        Button("Scan network") { onRescan?() }
                            .disabled(onRescan == nil)
                    }
                }
                note("Subnet to scan. Leave empty to use this Mac's own. Anything larger than /20 is refused. While no speaker is saved and none was forgotten, a scan that finds one speaker or one stereo pair saves it. Otherwise click Add to save one. A scan moves a saved speaker it recognises at a new address.")
                scanStatus
            }
        }
    }

    @ViewBuilder private var scanStatus: some View {
        switch scan.phase {
        case .idle:
            EmptyView()
        case .sweeping, .identifying:
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: scan.hosts > 0 ? Double(scan.done) / Double(scan.hosts) : 0)
                    .progressViewStyle(.linear)
                    .tint(Theme.olive)
                Text(scanProgressText).font(Theme.mono(11)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            scanResults
        case .failed(let message):
            Text("The scan did not start, because \(message).").font(Theme.body(11)).foregroundStyle(Theme.err)
                .fixedSize(horizontal: false, vertical: true)
        case .finished, .stopped:
            Text(scanSummary).font(Theme.body(11)).foregroundStyle(scan.found.isEmpty ? Theme.pendingFg : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            scanResults
        }
    }

    private var scanProgressText: String {
        if scan.hosts == 0 { return "Starting…" }
        if scan.phase == .identifying {
            return "Swept \(scan.cidr): \(addresses(scan.hosts)), \(scan.open) with port 80 open · \(secs(scan.seconds)). Asking them who they are…"
        }
        return "Sweeping \(scan.cidr): \(scan.done) of \(addresses(scan.hosts)), \(scan.open) with port 80 open · \(secs(scan.seconds))"
    }

    private var scanSummary: String {
        let devices = scan.found.count == 1 ? "1 Bang & Olufsen device" : "\(scan.found.count) Bang & Olufsen devices"
        let stopped = scan.phase == .stopped ? "Stopped after \(scan.done) of \(addresses(scan.hosts)). " : ""
        let added = scan.added.isEmpty ? "" : " \(scan.added.count) added."
        if scan.denied { return LocalNetwork.explanation }
        if scan.found.isEmpty {
            return "\(stopped)No Bang & Olufsen device answered on \(scan.cidr): \(addresses(scan.hosts)), \(scan.open) with port 80 open, \(secs(scan.seconds)). A speaker that is the secondary of a pair is not on the Wi-Fi and cannot be found this way."
        }
        return "\(stopped)Found \(devices) on \(scan.cidr): \(addresses(scan.hosts)), \(scan.open) with port 80 open, \(secs(scan.seconds)).\(added)"
    }

    private func secs(_ s: Double) -> String { String(format: "%.1f s", s) }

    /// A /32 sweeps one address.
    private func addresses(_ count: Int) -> String { count == 1 ? "1 address" : "\(count) addresses" }

    @ViewBuilder private var scanResults: some View {
        if !scan.found.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(scan.found, id: \.ip) { f in foundRow(f) }
            }
            .padding(.top, 2)
        }
    }

    private func foundRow(_ f: Found) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name.isEmpty ? f.model : "\(f.name) · \(f.model)")
                    .font(Theme.body(12, weight: .semibold)).foregroundStyle(Theme.ink)
                Text([f.ip, f.serial.isEmpty ? nil : "serial \(f.serial)", f.mac.isEmpty ? nil : f.mac]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.mono(10)).foregroundStyle(Theme.muted)
                if f.api != "ok" {
                    Text("Its API is not answering. A power cycle usually brings it back; it can be saved now and will show as offline until then.")
                        .font(Theme.body(10)).foregroundStyle(Theme.pendingFg)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            // A set-aside address is listed nowhere, so the device found there can be added.
            if settings.speakersInUse.contains(f.ip) {
                tag(scan.added.contains(f.ip) ? "added" : "saved", Theme.oliveText)
            } else {
                Button("Add") { add(f) }
            }
        }
        .padding(.vertical, 3)
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(Theme.body(10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.13)).clipShape(Capsule())
    }

    /// Add on a found row passes the serial number the scan read, so a later scan can match this address
    /// back to its device the way it does for a speaker the scan saved itself.
    private func add(_ f: Found) {
        speakerError = nil
        if let add = onAddSpeaker { add(f.ip, f.serial) } else { settings.add(f.ip, serial: f.serial) }
    }

    private func addSpeaker() {
        let base = newSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else {
            speakerError = "Enter an address first."
            return
        }
        guard SpeakerAPI.validate(base: base) else {
            speakerError = "Not a speaker address. Enter an address on your own network, such as 192.168.1.20 (10.x, 172.16–31.x, 192.168.x or 169.254.x)."
            return
        }
        // A set-aside address is listed nowhere: adding it uses it again (Settings.add).
        guard !settings.speakersInUse.contains(base) else {
            speakerError = "That speaker is already saved."
            return
        }
        speakerError = nil
        newSpeaker = ""
        if let add = onAddSpeaker {
            add(base, "")
        } else {
            settings.add(base)
        }
    }

    private func removeSpeaker(_ base: String) {
        speakerError = nil
        if let remove = onRemoveSpeaker {
            remove(base)
        } else {
            settings.forget(base)
        }
    }

    // — general ————————————————————————————————————————————————

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Open at launch")
                    Picker("Open at launch", selection: $settings.startMode) {
                        ForEach(Settings.StartMode.allCases) { mode in Text(mode.label).tag(mode) }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Appearance")
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(Settings.Appearance.allCases) { a in Text(a.label).tag(a) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .segmentedTint()
                    note("System follows macOS. Light and Dark apply to every window, the menu bar popover and the full panel.")
                    Toggle("Show times in UTC", isOn: $settings.showTimesInUTC)
                    note("Off: times use this Mac's time zone and format. The log file always records UTC.")
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Menu bar")
                    Toggle("Hide the Dock icon", isOn: $settings.menuBarOnly)
                    note("Also removes the app from the app switcher. Without the menu bar icon, open the app again from the Applications folder.")
                    Toggle("Show the volume next to the menu bar icon", isOn: $settings.showVolumeInMenuBar)
                }
            }
        }
    }

    // — sound tests ————————————————————————————————————————————————

    private var soundPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("How the speakers reach this Mac")
                    HStack(spacing: 8) {
                        Text("Test-sound port").font(Theme.body(12)).foregroundStyle(Theme.ink)
                        // No placeholder (see fieldHint) and no hint: this field is empty only while it is edited,
                        // and emptying it leaves mediaPort as it was, so this view cannot tell that it is empty.
                        // The note below names the default.
                        TextField("", value: mediaPort, format: .number.grouping(.never))
                            .textFieldTint()
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.mono(12))
                            .frame(width: 90)
                            .accessibilityLabel("Test-sound port")
                    }
                    note("8790 by default. 0 means pick a free port. The speakers download the test sounds from this Mac, so the port has to be reachable on the LAN. A new port is bound at the next launch.")
                    HStack(spacing: 8) {
                        Text("LAN address").font(Theme.body(12)).foregroundStyle(Theme.ink)
                        TextField("", text: $settings.mediaHostOverride)
                            .fieldHint(detectedLANIP.isEmpty ? "detected automatically" : detectedLANIP, shown: settings.mediaHostOverride.isEmpty)
                            .textFieldTint()
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.mono(12))
                            .frame(maxWidth: 200)
                            .accessibilityLabel("LAN address")
                    }
                    if mediaHostRejected {
                        Text("Not used: enter a host name or an IP address alone, without http:// or a port. The detected address applies.")
                            .font(Theme.body(11)).foregroundStyle(Theme.err)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        note("Only needed when the detected address is wrong, for example behind a VPN interface. Applies at once.")
                    }
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 10) {
                    heading("Test sounds")
                    slider("Test volume", value: testVolume, range: 0...100, step: 1, suffix: "")
                    voicePicker
                    Button(regenerating ? "Regenerating…" : "Regenerate test sounds") { regenerate() }
                        .disabled(onRegenerateSounds == nil || regenerating)
                    note("Regenerates the beeps and the spoken clips (Left, Right, This is speaker A, B and C) with the voice above.")
                }
            }
        }
    }

    /// The test AppDelegate.mediaBaseURL makes before it uses the override. A value that fails it is
    /// not used, so the pane says so in place of "Applies at once".
    private var mediaHostRejected: Bool {
        let host = settings.mediaHostOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return !host.isEmpty && (host.contains("://") || host.contains(":") || host.contains(" "))
    }

    private func regenerate() {
        guard let action = onRegenerateSounds, !regenerating else { return }
        regenerating = true
        Task { @MainActor in
            await action()
            regenerating = false
        }
    }

    private var voiceOptions: [String] {
        var list = voices
        let current = settings.speechVoice
        if !current.isEmpty && !list.contains(current) { list.insert(current, at: 0) }
        return list
    }

    /// Decided on the loaded system list, not on voiceOptions — that always contains at least the
    /// (possibly not installed) default voice, so the "no voices" branch could otherwise never show.
    @ViewBuilder private var voicePicker: some View {
        if voicesLoaded && voices.isEmpty {
            note("No system voices found, so no spoken clips can be made. Without them, the full panel plays beeps in their place and the speaker tests in the popover and the Control window fail.")
        } else {
            HStack(spacing: 8) {
                Text("Voice").font(Theme.body(12)).foregroundStyle(Theme.ink)
                Picker("Voice", selection: $settings.speechVoice) {
                    ForEach(voiceOptions, id: \.self) { v in Text(v).tag(v) }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }
        }
    }

    // — behaviour ————————————————————————————————————————————————

    private var behaviourPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Login")
                    Toggle("Start at login", isOn: Binding(
                        get: { loginStatus == .enabled },
                        set: { on in
                            loginError = settings.setStartAtLogin(on)
                            loginStatus = settings.loginItemStatus   // re-read: request may end in .requiresApproval
                        }))
                    if let message = loginError {
                        Text(message).font(Theme.body(11)).foregroundStyle(Theme.err)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 10) {
                    heading("Polling")
                    // The ranges are Settings' own clamps, so a stored value always fits the slider.
                    slider("Health check", value: $settings.healthIntervalSeconds, range: 1...60, step: 1, suffix: " s")
                    note("How often the app asks each speaker how it is doing. The full panel keeps its own timing.")
                    slider("Request timeout", value: $settings.requestTimeoutSeconds, range: 2...120, step: 1, suffix: " s")
                    note("How long a speaker may take to accept a change made in the popover or the Control window. Health checks and the full panel have their own limits.")
                }
            }
        }
    }

    // — updates ————————————————————————————————————————————————

    private var updatesPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Automatic checks")
                    Picker("Check for updates", selection: $settings.updateCheck) {
                        ForEach(Settings.UpdateCheck.allCases) { c in Text(c.label).tag(c) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .segmentedTint()
                    .accessibilityLabel("Check for updates")
                    .disabled(!updater.isAvailable)
                    if updater.isAvailable {
                        note("Updates come from the project's GitHub releases and are installed only after their signature is verified against the key built into this app.")
                    }
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Status")
                    Text(Version.stamp).font(Theme.mono(11)).foregroundStyle(Theme.muted)
                        .textSelection(.enabled)
                    Text(updater.statusText)
                        .font(Theme.body(12))
                        .foregroundStyle(updater.isFailed ? Theme.err : Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if updater.showsReleasesLink {
                        Link("Latest release: github.com/gf239/OpenBeosound/releases/latest",
                             destination: URL(string: "https://github.com/gf239/OpenBeosound/releases/latest")!)
                            .font(Theme.body(11)).foregroundStyle(Theme.terraText)
                    }
                    if updater.busy {
                        ProgressView().progressViewStyle(.linear).tint(Theme.controlTint)
                    }
                    HStack(spacing: 8) {
                        Button("Check now") { updater.checkNow() }
                            .disabled(!updater.isAvailable || updater.busy)
                        if let version = updater.availableVersion {
                            Button("Install \(version) and restart") { updater.installAndRelaunch() }
                                .disabled(updater.busy)
                        }
                    }
                }
            }
        }
    }

    // — about ————————————————————————————————————————————————

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            aboutCard
            removeCard
            ReleaseNotesView()
        }
        // The removal unregisters the login item, so the switch reads it again once the sheet closes.
        .sheet(isPresented: $showUninstall, onDismiss: { readLoginItem() }) {
            UninstallSheet(uninstaller: Uninstaller.shared)
        }
    }

    private var removeCard: some View {
        CardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                heading("Remove OpenBeosound")
                Text("Moves the app to the Trash, or deletes it permanently if you choose, and removes the data it keeps on this Mac: settings, log, test sounds, speech clips, panel data, caches, cookies, saved window state and the login-item registration. Before anything happens, you see the whole list with sizes and whether the app can remove itself. What can go while the app runs is removed straight away, with a live log. The rest is removed when you click Quit and finish, which quits the app.")
                    .font(Theme.body(12)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Remove OpenBeosound…") { showUninstall = true }
                    Spacer()
                }
            }
        }
    }

    private var aboutCard: some View {
        CardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    icon
                    VStack(alignment: .leading, spacing: 3) {
                        Text("OpenBeosound").font(Theme.heading(20)).foregroundStyle(Theme.ink)
                        Text(Version.stamp).font(Theme.mono(11)).foregroundStyle(Theme.muted)
                    }
                }
                Text("Bang & Olufsen Beolab 8 speakers, from the Mac menu bar. OpenBeosound controls the speakers directly over their local API: volume, bass, treble, Beosonic, listening modes, playback, stereo pairing and room compensation. It serves the test sounds from this Mac, so the speakers can fetch and play them. Nothing leaves your network except update checks and downloads from GitHub; automatic checks are off until you turn them on. No account, no cloud, no tracking.")
                    .font(Theme.body(12)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Built with Apple frameworks and the app's own code. No third-party dependencies.")
                    .font(Theme.body(11)).foregroundStyle(Theme.muted)
                Text("MIT License. Fonts: Caprasimo and Figtree, SIL Open Font License 1.1. Not affiliated with, endorsed by or sponsored by Bang & Olufsen.")
                    .font(Theme.body(11)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Original repository: github.com/gf239/OpenBeosound",
                     destination: URL(string: "https://github.com/gf239/OpenBeosound/")!)
                    .font(Theme.body(11)).foregroundStyle(Theme.terraText)
                Text("Vibecoded with Claude. (I (the human) hope all the AI slop is cleaned up :)")
                    .font(Theme.body(11)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let image = Bundle.main.image(forResource: "AppIcon") ?? Bundle.main.image(forResource: "Logo256") {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.terra)
                .frame(width: 64, height: 64)
        }
    }

    // — small pieces ————————————————————————————————————————————————

    private func heading(_ text: String) -> some View {
        Text(text).font(Theme.heading(14)).foregroundStyle(Theme.ink)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.body(11))
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(Theme.body(12)).foregroundStyle(Theme.ink)
                Spacer()
                Text(String(format: "%.0f", value.wrappedValue) + suffix)
                    .font(Theme.mono(11)).foregroundStyle(Theme.muted)
            }
            SnappingSlider(value: value, range: range, step: step).tint(Theme.controlTint)
                .accessibilityLabel(title)
        }
    }

    private var mediaPort: Binding<Int> {
        Binding(get: { settings.mediaPort },
                set: { settings.mediaPort = max(0, min(65535, $0)) })
    }

    private var testVolume: Binding<Double> {
        Binding(get: { Double(settings.testVolume) },
                set: { settings.testVolume = max(0, min(100, Int($0.rounded()))) })
    }
}
