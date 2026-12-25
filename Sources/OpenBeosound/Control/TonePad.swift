import Foundation
import SwiftUI

/// x runs warm (−1, left) to bright (+1, right), y relaxed (−1, bottom) to energetic (+1, top),
/// the same orientation the full panel draws. The dot follows the pointer; the write happens on release.
/// The arrow keys and the VoiceOver actions move the dot one step at a time; the write happens when they stop.
@MainActor
struct TonePad: View {
    let x: Double
    let y: Double
    let size: CGFloat
    let onCommit: (Double, Double) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var drag: CGPoint?
    /// Where the arrow keys or the VoiceOver actions have moved the dot, until its write starts.
    @ViewState private var nudged: (x: Double, y: Double)?
    @ViewState private var pendingCommit: Task<Void, Never>?

    /// One arrow press or one VoiceOver action.
    private static let step = 0.05

    private var dot: CGPoint {
        if let drag = drag { return drag }
        if let nudged = nudged { return point(x: nudged.x, y: nudged.y) }
        return point(x: x, y: y)
    }

    /// The values at the dot, as VoiceOver reads them.
    private var shown: (x: Double, y: Double) {
        if let drag = drag {
            let (vx, vy) = values(drag)
            return (x: vx, y: vy)
        }
        return nudged ?? (x: x, y: y)
    }

    private func point(x: Double, y: Double) -> CGPoint {
        // The speaker is the source of truth for x/y and isn't guaranteed to stay within ±1
        // (firmware rounding, or a value written by some other client); clamp so the dot stays on the pad.
        let cx = min(1, max(-1, x)), cy = min(1, max(-1, y))
        return CGPoint(x: CGFloat((cx + 1) / 2) * size, y: CGFloat((1 - cy) / 2) * size)
    }

    private func clamped(_ location: CGPoint) -> CGPoint {
        CGPoint(x: min(max(location.x, 0), size), y: min(max(location.y, 0), size))
    }

    private func values(_ p: CGPoint) -> (Double, Double) {
        let vx = Double(p.x / size) * 2 - 1
        let vy = 1 - Double(p.y / size) * 2
        return ((vx * 100).rounded() / 100, (vy * 100).rounded() / 100)
    }

    /// Moves the dot by one step, within the pad and rounded as a drag rounds, and writes it 300 ms
    /// after the last step, as DraftSliderRow does. Without the wait, each step of a held arrow key
    /// would start a verified write, with its read-back, on each speaker of the pair.
    private func nudge(dx: Double, dy: Double) {
        guard isEnabled, drag == nil else { return }            // the pointer has the dot until it lets go
        let from = nudged ?? (x: min(1, max(-1, x)), y: min(1, max(-1, y)))
        let nx = (min(1, max(-1, from.x + dx)) * 100).rounded() / 100
        let ny = (min(1, max(-1, from.y + dy)) * 100).rounded() / 100
        nudged = (x: nx, y: ny)
        pendingCommit?.cancel()
        pendingCommit = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            nudged = nil
            // Steps that cancel out write nothing, like a click that leaves the dot where it was.
            guard abs(nx - x) > 0.005 || abs(ny - y) > 0.005 else { return }
            onCommit(nx, ny)
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Theme.cream)
            RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line, lineWidth: 1)
            Path { p in
                p.move(to: CGPoint(x: size / 2, y: 0))
                p.addLine(to: CGPoint(x: size / 2, y: size))
                p.move(to: CGPoint(x: 0, y: size / 2))
                p.addLine(to: CGPoint(x: size, y: size / 2))
            }
            .stroke(Theme.line, lineWidth: 1)
            axisLabel("energetic").position(x: size / 2, y: 9)
            axisLabel("relaxed").position(x: size / 2, y: size - 9)
            axisLabel("warm").position(x: 20, y: size / 2 - 9)
            axisLabel("bright").position(x: size - 20, y: size / 2 - 9)
            Circle()
                .fill(Theme.terra)
                .frame(width: 12, height: 12)
                .opacity(isEnabled ? 1 : 0.35)       // dimmed as macOS dims a disabled control
                .position(dot)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)     // one control, not four loose axis labels
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged {
                    if drag == nil {                 // a drag replaces a nudge that is not written yet
                        pendingCommit?.cancel()
                        nudged = nil
                    }
                    drag = clamped($0.location)
                }
                .onEnded { gesture in
                    let p = clamped(gesture.location)
                    drag = nil
                    let (vx, vy) = values(p)
                    // A plain click (minimumDistance is 0, so a click is a zero-length drag) would
                    // otherwise still commit — a Beosonic write to both speakers for an unchanged value.
                    guard abs(vx - x) > 0.005 || abs(vy - y) > 0.005 else { return }
                    onCommit(vx, vy)
                }
        )
        .help("Beosonic: x warm ↔ bright, y relaxed ↔ energetic. Written to both speakers of a pair on release.")
        // Focusable as buttons are: Tab reaches the pad once Keyboard navigation is on in System Settings.
        // A plain focusable() would also take focus, and show its focus ring, on every click.
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .left:  nudge(dx: -Self.step, dy: 0)
            case .right: nudge(dx: Self.step, dy: 0)
            case .up:    nudge(dx: 0, dy: Self.step)
            case .down:  nudge(dx: 0, dy: -Self.step)
            @unknown default: break
            }
        }
        .accessibilityLabel("Beosonic")
        .accessibilityValue(String(format: "x %.2f, y %.2f", shown.x, shown.y))
        .accessibilityAction(named: "Warmer") { nudge(dx: -Self.step, dy: 0) }
        .accessibilityAction(named: "Brighter") { nudge(dx: Self.step, dy: 0) }
        .accessibilityAction(named: "More relaxed") { nudge(dx: 0, dy: -Self.step) }
        .accessibilityAction(named: "More energetic") { nudge(dx: 0, dy: Self.step) }
    }

    private func axisLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.body(8))
            .foregroundColor(Theme.muted)
    }
}
