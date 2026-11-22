import Foundation
import SwiftUI

/// A slider whose knob follows the speaker except while the user is holding it and while the write
/// that followed is under way: the draft lives here, the write happens on release, and the model's
/// value takes over again when the write has a result.
@MainActor
struct DraftSliderRow<Trailing: View>: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let prominent: Bool
    let format: (Double) -> String
    let badge: ApplyState
    let onCommit: (Double) -> Void
    let trailing: () -> Trailing

    @State private var draft: Double?
    @State private var dragging = false
    @State private var pendingCommit: Task<Void, Never>?

    init(title: String, value: Double, range: ClosedRange<Double>, step: Double, prominent: Bool,
         format: @escaping (Double) -> String, badge: ApplyState,
         onCommit: @escaping (Double) -> Void,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.value = value
        self.range = range
        self.step = step
        self.prominent = prominent
        self.format = format
        self.badge = badge
        self.onCommit = onCommit
        self.trailing = trailing
    }

    /// A keyboard nudge waiting out its debounce counts as holding the knob.
    @State private var nudging = false

    private var shown: Double {
        guard let draft else { return value }
        return dragging || nudging || badge.inProgress ? draft : value
    }

    private var binding: Binding<Double> {
        Binding(
            get: { shown },
            set: { new in
                draft = new
                // A keyboard nudge or a click on the track produces no drag session. Debounce these:
                // a held arrow key would otherwise start a verified write, with its read-back, per step.
                if !dragging {
                    pendingCommit?.cancel()
                    nudging = true
                    pendingCommit = Task {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        nudging = false
                        if new != value { onCommit(new) } else { draft = nil }
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title.uppercased())
                    .font(Theme.body(10, weight: .semibold))
                    .foregroundColor(Theme.muted)
                Text(format(shown))
                    .font(Theme.mono(prominent ? 15 : 12))
                    .foregroundColor(Theme.ink)
                Spacer(minLength: 6)
                ApplyBadge(state: badge)
                trailing()
            }
            ZStack {
                if range.lowerBound < 0 {
                    Rectangle()          // centre detent for the ±6 sliders
                        .fill(Theme.line)
                        .frame(width: 1, height: 12)
                }
                SnappingSlider(value: binding, range: range, step: step, onEditingChanged: { editing in
                    if editing {
                        pendingCommit?.cancel()      // an actual drag supersedes any debounced nudge
                        nudging = false
                        dragging = true
                        if draft == nil { draft = value }
                    } else {
                        dragging = false
                        // The draft stays while the write runs (see `shown`), so the knob does not
                        // jump back to the old value until the speaker has answered.
                        if let pending = draft, pending != value { onCommit(pending) } else { draft = nil }
                    }
                })
                .tint(Theme.terra)
                .accessibilityLabel(title)
            }
        }
        // The write has a result: the model's value is the truth again.
        .onChange(of: badge) { _, state in
            if !state.inProgress, !dragging, !nudging { draft = nil }
        }
    }
}

extension DraftSliderRow where Trailing == EmptyView {
    init(title: String, value: Double, range: ClosedRange<Double>, step: Double, prominent: Bool,
         format: @escaping (Double) -> String, badge: ApplyState,
         onCommit: @escaping (Double) -> Void) {
        self.init(title: title, value: value, range: range, step: step, prominent: prominent,
                  format: format, badge: badge, onCommit: onCommit, trailing: { EmptyView() })
    }
}
