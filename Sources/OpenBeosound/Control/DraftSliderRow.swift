import Foundation
import SwiftUI

/// A slider whose knob follows the speaker except while the user is holding it: the draft lives
/// here, the write happens on release, and the model's value takes over again as soon as it lands.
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

    private var shown: Double { draft ?? value }

    private var binding: Binding<Double> {
        Binding(
            get: { shown },
            set: { new in
                draft = new
                // A keyboard nudge or a click on the track produces no drag session. Debounce these:
                // held arrow-key repeat would otherwise fire a full verified write (with its own
                // 0.5-4s read-back poll) per step, and PairModel.write doesn't cancel the previous
                // in-flight write for the same key, so late read-backs could clobber a newer value.
                if !dragging {
                    pendingCommit?.cancel()
                    pendingCommit = Task {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        draft = nil
                        if new != value { onCommit(new) }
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
                Slider(value: binding, in: range, step: step, onEditingChanged: { editing in
                    if editing {
                        pendingCommit?.cancel()      // an actual drag supersedes any debounced nudge
                        dragging = true
                        if draft == nil { draft = value }
                    } else {
                        dragging = false
                        let pending = draft
                        draft = nil
                        if let pending = pending, pending != value { onCommit(pending) }
                    }
                })
                .tint(Theme.terra)
                .accessibilityLabel(title)
            }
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
