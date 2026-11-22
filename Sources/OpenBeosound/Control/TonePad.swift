import Foundation
import SwiftUI

/// x runs warm (−1, left) to bright (+1, right), y relaxed (−1, bottom) to energetic (+1, top),
/// the same orientation the web panel draws. The dot follows the pointer; the write happens on release,
/// and the dot stays where it was dropped until that write has a result.
struct TonePad: View {
    let x: Double
    let y: Double
    let size: CGFloat
    let badge: ApplyState
    let onCommit: (Double, Double) -> Void

    @State private var drag: CGPoint?
    @State private var dropped: CGPoint?

    private var dot: CGPoint {
        if let drag = drag { return drag }
        if let dropped, badge.inProgress { return dropped }
        return point(x: x, y: y)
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
                .position(dot)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag = clamped($0.location) }
                .onEnded { gesture in
                    let p = clamped(gesture.location)
                    drag = nil
                    let (vx, vy) = values(p)
                    // A plain click (minimumDistance is 0, so a click is a zero-length drag) would
                    // otherwise still commit — a Beosonic write to every speaker for an unchanged value.
                    guard abs(vx - x) > 0.005 || abs(vy - y) > 0.005 else { return }
                    dropped = p
                    onCommit(vx, vy)
                }
        )
        .help("Beosonic: x warm ↔ bright, y relaxed ↔ energetic. Written to every speaker on release.")
    }

    private func axisLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.body(8))
            .foregroundColor(Theme.muted)
    }
}
