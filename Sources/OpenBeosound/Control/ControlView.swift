import Foundation
import SwiftUI

// The everyday mode: what the speakers are doing and the handful of controls worth reaching for
// while music is playing. The full panel exists for inspection; this view stays quiet on purpose.


@MainActor
struct ControlView: View {
    @ObservedObject var model: PairModel
    var compact: Bool
    /// False only when the app measures the natural height of the content to size the popover.
    var scrolls: Bool = true

    // Set by the caller after construction; the view itself owns no window or menu.
    var onOpenFullPanel: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    @MainActor init(model: PairModel, compact: Bool = false, scrolls: Bool = true) {
        _model = ObservedObject(wrappedValue: model)
        self.compact = compact
        self.scrolls = scrolls
    }

    // Chainable setters, because a view built inside another view's body cannot be mutated after init.
    func openingFullPanel(_ action: @escaping () -> Void) -> ControlView {
        var copy = self
        copy.onOpenFullPanel = action
        return copy
    }

    func openingSettings(_ action: @escaping () -> Void) -> ControlView {
        var copy = self
        copy.onOpenSettings = action
        return copy
    }

    private var gap: CGFloat { compact ? 10 : 14 }
    private var pad: CGFloat { compact ? 12 : 16 }
    private var padSize: CGFloat { compact ? 120 : 140 }

    /// The speaker whose values represent the pair: the primary drives it, a lone speaker represents itself.
    private var lead: PairModel.Speaker? { model.primary ?? model.speakers.first }

    /// Mode the user just tapped, shown active immediately instead of waiting for the next slow-tick
    /// refresh of model.activeModeID (up to ~20s at the default interval).
    @State private var pendingMode: Int?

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
                emptyState
            } else {
                speakerTiles
                soundCard
                toneCard
                if !model.modes.isEmpty { modesCard }
                playbackCard
            }
            footer
        }
        .padding(pad)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(Theme.heading(compact ? 17 : 21))
                    .foregroundColor(Theme.ink)
                    .lineLimit(1)
                Text(Version.stamp)
                    .font(Theme.mono(9))
                    .foregroundColor(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if model.pairName != nil && !model.linkQuality.isEmpty {
                Text(model.linkQuality)
                    .font(Theme.mono(10))
                    .foregroundColor(Theme.statusColor(model.linkQuality))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(Theme.statusColor(model.linkQuality).opacity(0.13))
                    )
                    .help(model.linkDetail.isEmpty ? "Quality of the wireless link between the two speakers" : model.linkDetail)
            }
        }
    }

    private var headline: String {
        if let name = model.pairName, !name.isEmpty { return name }
        if let only = lead?.name, !only.isEmpty { return only }
        return "Speakers"
    }

    private var emptyState: some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("No speakers yet.")
                    .font(Theme.body(13, weight: .semibold))
                    .foregroundColor(Theme.ink)
                Text("Add a speaker address in Settings, or scan the network there.")
                    .font(Theme.body(11))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { onOpenSettings?() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.terra)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - The two speakers

    // model.speakers is already ordered left → unknown → right; rendering it in order keeps the
    // left-channel speaker on the left of the screen, which is the whole point of the tiles.
    private var speakerTiles: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(model.speakers) { speaker in
                tile(speaker)
            }
        }
    }

    private func tile(_ speaker: PairModel.Speaker) -> some View {
        CardBox(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(sideMark(speaker.side))
                        .font(Theme.mono(10))
                        .foregroundColor(Theme.cream)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(speaker.online ? Theme.olive : Theme.muted))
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
        .opacity(speaker.online ? 1 : 0.45)
        .help(speaker.base)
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

    // MARK: - Volume, bass, treble

    private var soundCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: gap) {
                DraftSliderRow(title: "Volume", value: Double(lead?.volume ?? 0), range: 0...100, step: 1,
                               prominent: true, format: { String(Int($0.rounded())) },
                               badge: applyState("volume", "mute"),
                               onCommit: { model.setVolume(Int($0.rounded())) },
                               trailing: { muteButton })
                DraftSliderRow(title: "Bass", value: Double(lead?.bass ?? 0), range: -6...6, step: 1,
                               prominent: false, format: { signed(Int($0.rounded())) },
                               badge: applyState("bass"),
                               onCommit: { model.setBass(Int($0.rounded())) })
                DraftSliderRow(title: "Treble", value: Double(lead?.treble ?? 0), range: -6...6, step: 1,
                               prominent: false, format: { signed(Int($0.rounded())) },
                               badge: applyState("treble"),
                               onCommit: { model.setTreble(Int($0.rounded())) })
            }
        }
    }

    private var muteButton: some View {
        let muted = lead?.muted ?? false
        return Button { model.toggleMute() } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .buttonStyle(.bordered)
        .tint(muted ? Theme.terra : Theme.olive)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute" : "Mute")
    }

    // MARK: - Beosonic, directivity, loudness

    private var toneCard: some View {
        CardBox {
            VStack(alignment: .leading, spacing: gap) {
                HStack(alignment: .top, spacing: 12) {
                    TonePad(x: lead?.toneX ?? 0, y: lead?.toneY ?? 0, size: padSize,
                            onCommit: { x, y in model.setTone(x: x, y: y) })
                    VStack(alignment: .leading, spacing: 6) {
                        label("Beosonic")
                        Text(String(format: "x %.2f   warm ↔ bright", lead?.toneX ?? 0))
                            .font(Theme.mono(10))
                            .foregroundColor(Theme.muted)
                        Text(String(format: "y %.2f   relaxed ↔ energetic", lead?.toneY ?? 0))
                            .font(Theme.mono(10))
                            .foregroundColor(Theme.muted)
                        ApplyBadge(state: applyState("tone", "toneTouch", "tt"))
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        label("Directivity")
                        Picker("Directivity", selection: directivity) {
                            Text("Narrow").tag("narrow")
                            Text("Wide").tag("wide")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        ApplyBadge(state: applyState("directivity", "dirloud"))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        label("Loudness")
                        Picker("Loudness", selection: loudness) {
                            Text("On").tag(true)
                            Text("Off").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        ApplyBadge(state: applyState("loudness", "dirloud"))
                    }
                }
            }
        }
    }

    private var directivity: Binding<String> {
        Binding(
            get: { lead?.directivity ?? "narrow" },        // matches PairModel.Speaker's own default
            set: { new in
                guard new != (lead?.directivity ?? "narrow") else { return }
                model.setDirectivity(new)
            }
        )
    }

    private var loudness: Binding<Bool> {
        Binding(
            get: { lead?.loudness ?? false },
            set: { new in
                guard new != (lead?.loudness ?? false) else { return }
                model.setLoudness(new)
            }
        )
    }

    // MARK: - Listening modes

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
                            let active = chip.id == (pendingMode ?? model.activeModeID)
                            Button {
                                pendingMode = chip.id
                                model.activateMode(chip.id)
                            } label: {
                                Text(chip.name)
                                    .font(Theme.body(11, weight: active ? .semibold : .regular))
                                    .foregroundColor(active ? Theme.cream : Theme.ink)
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
        // Once the write settles (either way) model.activeModeID is authoritative again; stop
        // overriding the highlight so a later external change is reflected instead of stuck on tap.
        .onChange(of: model.apply["mode"]) { _, state in
            switch state {
            case .applied, .failed: pendingMode = nil
            default: break
            }
        }
    }

    // MARK: - Playback, standby, test sounds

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
                        .help("Send the pair to standby")
                }
                HStack(spacing: 8) {
                    ApplyBadge(state: applyState("transport", "play"))
                    ApplyBadge(state: applyState("standby", "power", "pair"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Speaker test")
                    HStack(spacing: 6) {
                        testButton("◀ Say “Left”", .left, "Plays “Left” on the speaker the pair calls LEFT — it must come from your left.")
                        testButton("Say “Right” ▶", .right, "Plays “Right” on the speaker the pair calls RIGHT — it must come from your right.")
                        testButton("Say “A” on both", .both, "Plays “This is speaker A” on both speakers at once.")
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
        .accessibilityLabel(help)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Full panel") { onOpenFullPanel?() }
                .buttonStyle(.bordered)
                .tint(Theme.terra)
                .help("Open the full web panel with every reading and control")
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

    // MARK: - Small helpers

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Theme.body(10, weight: .semibold))
            .foregroundColor(Theme.muted)
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    /// The badge for one control. Several spellings are accepted for the same control so the view
    /// keeps working whichever key the model files the write under.
    private func applyState(_ keys: String...) -> ApplyState {
        for key in keys {
            if let state = model.apply[key], state != .idle { return state }
        }
        guard let first = keys.first else { return .idle }
        return model.apply[first] ?? .idle
    }
}
