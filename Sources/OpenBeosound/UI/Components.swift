import AppKit
import Foundation
import SwiftUI

/// A rounded card, the panel's basic surface.
struct CardBox<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)   // cards line up instead of hugging their text
            .padding(padding)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// The badge next to every control. "applied" means the speaker reported the value back; a
/// request with nothing to read back (next or previous track) says "sent". A speaker test says
/// "fetched" once the speaker has fetched its clip from this Mac.
struct ApplyBadge: View {
    let state: ApplyState
    var body: some View {
        if case .idle = state { EmptyView() } else {
            Text(state.text)
                .font(Theme.body(11))
                .foregroundStyle(state.fg)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(state.bg)
                .clipShape(Capsule())
                .help(state.help)
        }
    }
}

enum ApplyState: Equatable {
    case idle
    case sending
    case verifying
    case applied(Date)
    case sent(Date)
    case fetched(Date)
    case failed(String)

    /// A write is on its way and has no result yet.
    var inProgress: Bool { self == .sending || self == .verifying }

    var text: String {
        switch self {
        case .idle:            return ""
        case .sending:         return "sending…"
        case .verifying:       return "verifying…"
        case .applied(let d):  return "applied \(TimeText.time(d))"
        case .sent(let d):     return "sent \(TimeText.time(d))"
        case .fetched(let d):  return "fetched \(TimeText.time(d))"
        case .failed(let m):   return m.count > 46 ? String(m.prefix(46)) + "…" : m
        }
    }
    var help: String {
        switch self {
        case .failed(let m): return m
        case .applied(let d): return "The speaker reported this value back at \(TimeText.stamp(d))."
        case .sent(let d): return "The speaker accepted the request at \(TimeText.stamp(d)). There is no value to read back."
        case .fetched(let d): return "The clip was fetched from this Mac at \(TimeText.stamp(d))."
        default: return ""
        }
    }
    var fg: Color {
        switch self {
        case .applied, .sent, .fetched: return Theme.okFg
        case .failed:  return Theme.failFg
        default:       return Theme.pendingFg
        }
    }
    var bg: Color {
        switch self {
        case .applied, .sent, .fetched: return Theme.oliveLight
        case .failed:  return Theme.failBg
        default:       return Theme.pendingBg
        }
    }
}

extension View {
    /// Every hosted root gets the product's accent instead of the system blue. The appearance itself
    /// (Light, Dark or System) is set on the application from Settings.
    func tinted() -> some View {
        self.tint(Theme.controlTint)
    }

    /// For a text field: Theme.terra, from which macOS draws its caret and selection (see Theme.controlTint).
    func textFieldTint() -> some View {
        self.tint(Theme.terra)
    }

    /// For a segmented picker: controlTint in light, macOS's own look in dark. In dark, the selected segment of a
    /// tinted picker came out at 1.6:1 against the others from controlTint and 1.1:1 from terra. macOS's own look
    /// gives 2.2:1 to 2.3:1 and is 2 pt taller.
    func segmentedTint() -> some View {
        modifier(SegmentedTint())
    }

    /// The hint of a text field, drawn in Theme.muted while `shown`, where macOS would draw a placeholder. macOS
    /// draws its own placeholder at 1.8:1 in light and ignores the colour of a prompt, so a field with this hint
    /// has no placeholder. Apply it before the field's font, which the hint then shares. While shown, the hint is
    /// also the field's accessibility hint.
    func fieldHint(_ hint: String, shown: Bool) -> some View {
        overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
            if shown { FieldHint(text: hint) }
        }
        .accessibilityHint(shown ? hint : "")
    }
}

private struct SegmentedTint: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        // One view in both appearances, so a change of appearance keeps the same control and its keyboard focus.
        // An if-else would build a new control at each change.
        content.tint(colorScheme == .dark ? Color?.none : Theme.controlTint)
    }
}

private struct FieldHint: View {
    let text: String
    @Environment(\.isEnabled) private var isEnabled

    /// Where a rounded text field starts its text: 2 pt into the area its cell draws in. That area differs
    /// between the look of macOS 14 and that of macOS 26, which an app gets depending on the SDK it is built with.
    private static let inset: CGFloat = {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        field.bezelStyle = .roundedBezel
        return (field.cell?.drawingRect(forBounds: field.bounds).minX ?? 9) + 2
    }()

    var body: some View {
        Text(text)
            .foregroundStyle(Theme.muted)
            .opacity(isEnabled ? 1 : 0.6)          // a disabled field dims its text too
            .lineLimit(1)
            .padding(.horizontal, Self.inset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A slider that lands on multiples of `step`. macOS draws one tick mark per step, and past two dozen
/// they run together into a solid bar, so a longer range snaps without them.
struct SnappingSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var onEditingChanged: (Bool) -> Void = { _ in }

    static let maxTicks = 24.0

    var body: some View {
        if (range.upperBound - range.lowerBound) / step <= Self.maxTicks {
            Slider(value: $value, in: range, step: step, onEditingChanged: onEditingChanged)
        } else {
            Slider(value: snapped, in: range, onEditingChanged: onEditingChanged)
        }
    }

    private var snapped: Binding<Double> {
        Binding(
            get: { value },
            set: { new in
                let steps = ((new - range.lowerBound) / step).rounded()
                value = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
            }
        )
    }
}
