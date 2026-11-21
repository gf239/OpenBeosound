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

/// The write-verification badge used next to every control: the app never claims a value is
/// applied until it has read it back from the speaker.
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
    case sending(String)
    case verifying
    case applied(Date)
    case failed(String)

    var text: String {
        switch self {
        case .idle:            return ""
        case .sending(let s):  return s.isEmpty ? "sending…" : s
        case .verifying:       return "verifying…"
        case .applied(let d):  return "applied \(TimeText.time(d))"
        case .failed(let m):   return m.count > 46 ? String(m.prefix(46)) + "…" : m
        }
    }
    var help: String {
        switch self {
        case .failed(let m): return m
        case .applied(let d): return "The speaker reported this value back at \(TimeText.stamp(d))."
        default: return ""
        }
    }
    var fg: Color {
        switch self {
        case .applied: return Theme.okFg
        case .failed:  return Theme.failFg
        default:       return Theme.pendingFg
        }
    }
    var bg: Color {
        switch self {
        case .applied: return Theme.oliveLight
        case .failed:  return Theme.failBg
        default:       return Theme.pendingBg
        }
    }
}

extension View {
    /// Every hosted root gets the product's accent instead of the system blue. The appearance itself
    /// (Light, Dark or System) is set on the application from Settings.
    func tinted() -> some View {
        self.tint(Theme.terra)
    }
}
