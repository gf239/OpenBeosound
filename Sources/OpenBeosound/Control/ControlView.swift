import Foundation
import SwiftUI

/// The everyday view: what the speakers are doing and the handful of controls worth reaching for
/// while music is playing. The full panel exists for inspection; this view stays quiet on purpose.
/// It acts on one speaker or one stereo pair, the lead's group; Selection.swift says which.
@MainActor
struct ControlView: View {
    @ObservedObject var model: PairModel
    /// Read only while the view has no speaker to show, by the part that says what the network scan is doing.
    let scan: ScanModel
    var compact: Bool
    /// False only when the app measures the natural height of the content to size the popover.
    var scrolls: Bool = true

    // Set by the caller after construction; the view itself owns no window or menu.
    var onOpenFullPanel: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    @MainActor init(model: PairModel, scan: ScanModel? = nil, compact: Bool = false, scrolls: Bool = true) {
        _model = ObservedObject(wrappedValue: model)
        self.scan = scan ?? .shared
        self.compact = compact
        self.scrolls = scrolls
    }

    private var gap: CGFloat { compact ? 10 : 14 }
    private var pad: CGFloat { compact ? 12 : 16 }
    private var padSize: CGFloat { compact ? 120 : 140 }

    /// The speaker whose values represent the pair: the primary drives it, a lone speaker represents itself.
    private var lead: PairModel.Speaker? { model.lead }

    // What each control shows: the value the user has just asked for while its write is under way
    // (PairModel.pending), otherwise the speaker's last reported one. A control's setter compares with
    // the same value, so changing it back during the write is a new write, not a no-op.
    private var shownVolume: Int { model.pending.volume ?? lead?.volume ?? 0 }
    private var shownMuted: Bool { model.pending.muted ?? lead?.muted ?? false }
    private var shownBass: Int { model.pending.bass ?? lead?.bass ?? 0 }
    private var shownTreble: Int { model.pending.treble ?? lead?.treble ?? 0 }
    private var shownToneX: Double { model.pending.toneX ?? lead?.toneX ?? 0 }
    private var shownToneY: Double { model.pending.toneY ?? lead?.toneY ?? 0 }
    /// nil, with no segment selected, until the speaker has reported one.
    private var shownDirectivity: String? { known ? model.pending.directivity ?? lead?.directivity : nil }
    private var shownLoudness: Bool? { known ? model.pending.loudness ?? lead?.loudness : nil }

    /// Whether the lead has answered since launch. Until then its values are placeholders, shown as "–".
    private var known: Bool { lead?.lastOnline != nil }
    /// The controls are disabled once the lead no longer counts as answering: they would all fail.
    private var usable: Bool { lead.map(Selection.countsAsAnswering) ?? false }

    var body: some View {
        // Always scrollable, including in the popover: a popover that sizes itself to its content
        // grows taller than the space under the menu bar, and macOS then slides its top off screen.
        // The app caps the popover's height, and this scrolls whatever does not fit.
        Group {
            if scrolls {
                ScrollView(.vertical) { content }
            } else {
                content            // measured, never displayed: gives the popover its natural height
            }
        }
        .background(Theme.cream)
        .frame(minWidth: compact ? 340 : 320)
        // scrolls is false only for the throwaway copy the popover renders offscreen to measure its
        // height; refreshing there would fire a second, pointless network round-trip on every open.
        .onAppear { if scrolls { model.refreshNow() } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: gap) {
            header
            if model.speakers.isEmpty {
                NoSpeakers(scan: scan, settings: .shared, onOpenSettings: onOpenSettings)
            } else {
                speakerTiles
                if !model.others.isEmpty { otherSpeakers }
                Group {
                    soundCard
                    toneCard
                    if !model.modes.isEmpty { modesCard }
                    playbackCard
                }
                .disabled(!usable)
            }
            footer
        }
        .padding(pad)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // — header ————————————————————————————————————————————————

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                Text(headline)
                    .font(Theme.heading(compact ? 17 : 21))
                    .foregroundColor(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let link = Selection.linkBadge(pairName: model.pairName, quality: model.linkQuality,
                                                  detail: model.linkDetail, leadOnline: lead?.online == true) {
                    Text(link.text)
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.statusColor(link.text))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(Theme.statusGround(link.text))
                        )
                        .help(link.help)
                }
            }
            // Below the title row, across the whole width: beside the link badge it broke into two lines.
            Text(Version.stamp)
                .font(Theme.mono(9))
                .foregroundColor(Theme.muted)
                .lineLimit(2)                          // wraps rather than hiding the build time
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headline: String {
        if let name = model.pairName, !name.isEmpty { return name }
        if let only = lead?.name, !only.isEmpty { return only }
        return "Speakers"
    }

    // — the two speakers ————————————————————————————————————————

    // model.group keeps the order of model.speakers, left → unknown → right; rendering it in order keeps
    // the left-channel speaker on the left of the screen, which is the whole point of the tiles.
    private var speakerTiles: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(model.group) { speaker in
                tile(speaker)
            }
        }
    }

    /// Saved speakers outside the lead's group, one line each. The controls do not reach them.
    private var otherSpeakers: some View {
        CardBox(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                label("Other speakers")
                ForEach(model.others) { speaker in
                    HStack(spacing: 6) {
                        Text(speaker.name)
                            .font(Theme.body(12, weight: .semibold))
                            .foregroundColor(Theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(speaker.status)
                            .font(Theme.mono(11))
                            .foregroundColor(Theme.statusColor(speaker.status))
                    }
                    .help(speaker.base)
                    .accessibilityElement(children: .combine)
                }
                Text("Not reached by the controls here.")
                    .font(Theme.body(10))
                    .foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tile(_ speaker: PairModel.Speaker) -> some View {
        CardBox(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(sideMark(speaker.side))
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.onAccent)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(speaker.online ? Theme.olive : Theme.muted))
                        .accessibilityLabel(speaker.side == .left ? "Left speaker" : "Right speaker")
                        .accessibilityHidden(speaker.side == .unknown)
                    Text(speaker.name)
                        .font(Theme.body(12, weight: .semibold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                }
                Text(speaker.status)
                    .font(Theme.mono(11))
                    .foregroundColor(Theme.statusColor(speaker.status))
                if speaker.online {
                    if !nowPlaying(speaker).isEmpty {
                        Text(nowPlaying(speaker))
                            .font(Theme.body(10))
                            .foregroundColor(Theme.muted)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(lastSeen(speaker))
                        .font(Theme.body(10))
                        .foregroundColor(Theme.muted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(speaker.base)
        .accessibilityElement(children: .combine)
    }

    private func sideMark(_ side: PairModel.Side) -> String {
        switch side {
        case .left: return "L"
        case .right: return "R"
        case .unknown: return "·"
        }
    }

    private func nowPlaying(_ speaker: PairModel.Speaker) -> String {
        [speaker.source, speaker.track]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// When the speaker last answered (not when it was last asked, which is every few seconds); with
    /// the date once it is not today, so a stale time in a menu-bar app that runs for days does not
    /// read as "just now".
    private func lastSeen(_ speaker: PairModel.Speaker) -> String {
        guard let at = speaker.lastOnline else {
            return speaker.lastCheck == nil ? "not checked yet" : "not seen since launch"
        }
        return "last seen " + TimeText.recent(at)
    }

    // — volume, bass, treble ————————————————————————————————————

    private var soundCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: gap) {
                DraftSliderRow(title: "Volume", value: Double(shownVolume), range: 0...100, step: 1,
                               prominent: true, format: { known ? String(Int($0.rounded())) : "–" },
                               badge: volumeBadge,
                               onCommit: { model.setVolume(Int($0.rounded())) },
                               trailing: { muteButton })
                DraftSliderRow(title: "Bass", value: Double(shownBass), range: -6...6, step: 1,
                               prominent: false, format: { known ? signed(Int($0.rounded())) : "–" },
                               badge: applyState("bass"),
                               onCommit: { model.setBass(Int($0.rounded())) },
                               trailing: { retryButton("bass", "Bass") })
                DraftSliderRow(title: "Treble", value: Double(shownTreble), range: -6...6, step: 1,
                               prominent: false, format: { known ? signed(Int($0.rounded())) : "–" },
                               badge: applyState("treble"),
                               onCommit: { model.setTreble(Int($0.rounded())) },
                               trailing: { retryButton("treble", "Treble") })
            }
        }
    }

    /// Volume and mute sit in one row and share its badge: busy while either write runs, then the
    /// failure of either, named, and otherwise the later of the two results.
    private var volumeBadge: ApplyState {
        let volume = applyState("volume"), mute = applyState("mute")
        if volume.inProgress || mute.inProgress { return .sending }
        switch (volume, mute) {
        case (.failed(let v), .failed(let m)): return .failed("volume: \(v) · mute: \(m)")
        case (.failed(let v), _): return .failed(v)
        case (_, .failed(let m)): return .failed("mute: \(m)")
        case (.applied(let v), .applied(let m)): return .applied(max(v, m))
        case (_, .idle): return volume
        default: return mute
        }
    }

    private var muteButton: some View {
        let muted = shownMuted
        return Button { model.toggleMute() } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .buttonStyle(.bordered)
        .tint(muted ? Theme.controlTint : Theme.olive)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute" : "Mute")
    }

    // — Beosonic, directivity, loudness ————————————————————————————————————

    private var toneCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: gap) {
                HStack(alignment: .top, spacing: 12) {
                    TonePad(x: shownToneX, y: shownToneY, size: padSize,
                            onCommit: { x, y in model.setTone(x: x, y: y) })
                    VStack(alignment: .leading, spacing: 6) {
                        label("Beosonic")
                        axisReading("x", shownToneX, "warm ↔ bright")
                        axisReading("y", shownToneY, "relaxed ↔ energetic")
                        ApplyBadge(state: applyState("tone"))
                        retryButton("tone", "Beosonic")
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        label("Directivity")
                        Picker("Directivity", selection: directivity) {
                            Text("Narrow").tag(String?.some("narrow"))
                            Text("Wide").tag(String?.some("wide"))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .segmentedTint()
                        ApplyBadge(state: applyState("directivity"))
                        retryButton("directivity", "Directivity")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        label("Loudness")
                        Picker("Loudness", selection: loudness) {
                            Text("On").tag(Bool?.some(true))
                            Text("Off").tag(Bool?.some(false))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .segmentedTint()
                        ApplyBadge(state: applyState("loudness"))
                        retryButton("loudness", "Loudness")
                    }
                }
            }
        }
    }

    private var directivity: Binding<String?> {
        Binding(
            get: { shownDirectivity },
            set: { new in
                guard let new, new != shownDirectivity else { return }
                model.setDirectivity(new)
            }
        )
    }

    private var loudness: Binding<Bool?> {
        Binding(
            get: { shownLoudness },
            set: { new in
                guard let new, new != shownLoudness else { return }
                model.setLoudness(new)
            }
        )
    }

    private func axisReading(_ axis: String, _ value: Double, _ meaning: String) -> some View {
        HStack(spacing: 6) {
            Text(known ? String(format: "\(axis) % .2f", value) : "\(axis)  –").font(Theme.mono(10))
            Text(meaning).font(Theme.body(10))
        }
        .foregroundColor(Theme.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    // — listening modes —————————————————————————————————————————

    private struct ModeChip: Identifiable {
        let id: Int
        let name: String
    }

    private var modeChips: [ModeChip] {
        model.modes.map { ModeChip(id: $0.id, name: $0.name) }
    }

    private var modesCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 6) {
                label("Listening mode")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(modeChips) { chip in
                            let active = chip.id == (model.pending.mode ?? model.activeModeID)
                            Button {
                                model.activateMode(chip.id)
                            } label: {
                                Text(chip.name)
                                    .font(Theme.body(11, weight: active ? .semibold : .regular))
                                    .foregroundColor(active ? Theme.onAccent : Theme.ink)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(active ? Theme.terra : Theme.cream)
                                            .overlay(Capsule().stroke(Theme.line, lineWidth: active ? 0 : 1))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(active ? "Active mode" : "Activate \(chip.name)")
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 1)
                }
                ApplyBadge(state: applyState("mode"))
            }
        }
    }

    // — playback, standby, test sounds ————————————————————————————————————

    private var playbackCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: gap) {
                HStack(spacing: 6) {
                    transportButton("backward.end.fill", "Previous track", "prev")
                    transportButton("play.fill", "Play", "play")
                    transportButton("pause.fill", "Pause", "pause")
                    transportButton("forward.end.fill", "Next track", "skip")
                    Spacer(minLength: 12)
                    Button("Standby") { model.standby() }
                        .buttonStyle(.bordered)
                        .tint(Theme.muted)
                        .help("Send the speakers to standby")
                }
                HStack(spacing: 8) {
                    ApplyBadge(state: applyState("transport"))
                    ApplyBadge(state: applyState("standby"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Speaker test")
                    HStack(spacing: 6) {
                        // Only a stereo pair has a left and a right speaker.
                        if model.pairName != nil {
                            testButton("◀ Say “Left”", .left, "Plays “Left” on the speaker the pair calls LEFT. It must come from your left.")
                            testButton("Say “Right” ▶", .right, "Plays “Right” on the speaker the pair calls RIGHT. It must come from your right.")
                            testButton("Say “A” on both", .both, "Plays “This is speaker A” on both speakers at once.")
                        } else {
                            testButton("Say “A”", .both, "Plays “This is speaker A”.")
                        }
                    }
                    ApplyBadge(state: applyState("test"))
                }
            }
        }
    }

    private func transportButton(_ symbol: String, _ help: String, _ command: String) -> some View {
        Button {
            model.transport(command)
        } label: {
            Image(systemName: symbol).frame(width: 18)
        }
        .buttonStyle(.bordered)
        .tint(Theme.olive)
        .help(help)
        .accessibilityLabel(help)
    }

    private func testButton(_ title: String, _ which: PairModel.TestSound, _ help: String) -> some View {
        Button {
            model.playTest(which)
        } label: {
            Text(title)
                .font(Theme.body(10))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(Theme.oliveLight)
        .help(help)
        .accessibilityLabel(title.trimmingCharacters(in: CharacterSet(charactersIn: "◀▶ ")))
        .accessibilityHint(help)
    }

    // — footer ————————————————————————————————————————————————

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Full panel") { onOpenFullPanel?() }
                .buttonStyle(.bordered)
                .tint(Theme.controlTint)
                .help("Open the full panel")
            Spacer(minLength: 8)
            Button {
                onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.bordered)
            .tint(Theme.muted)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }

    // — small helpers ———————————————————————————————————————————

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Theme.body(10, weight: .semibold))
            .foregroundColor(Theme.muted)
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    /// Next to the badge of a tone setting that failed on a speaker of the pair: sends the same value again.
    @ViewBuilder private func retryButton(_ key: String, _ name: String) -> some View {
        if model.canRetry(key) {
            Button("Retry") { model.retry(key) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.controlTint)
                .help("Send the same value again")
                .accessibilityLabel("Retry \(name)")
        }
    }

    /// The badge for one control, by the key PairModel reports its writes under.
    private func applyState(_ key: String) -> ApplyState {
        model.apply[key] ?? .idle
    }
}

/// What the view shows while it has no speaker to show: that it is asking the saved speakers, or what the
/// network scan is doing or found. It follows the scan on its own, so the progress of a sweep does not
/// redraw the whole view.
private struct NoSpeakers: View {
    @ObservedObject var scan: ScanModel
    @ObservedObject var settings: Settings
    var onOpenSettings: (() -> Void)?

    private var note: String {
        ScanPolicy.emptyNote(phase: scan.phase, found: scan.found, saved: settings.speakersInUse, denied: scan.denied)
    }

    var body: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(ScanPolicy.emptyTitle(saved: settings.speakersInUse))
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundColor(Theme.ink)
                if !note.isEmpty {
                    Text(note)
                        .font(Theme.body(11))
                        .foregroundColor(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Open Settings") { onOpenSettings?() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.prominentTint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
