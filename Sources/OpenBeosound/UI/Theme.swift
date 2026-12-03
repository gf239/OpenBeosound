import AppKit
import Foundation
import SwiftUI

/// The panel's design language, in native form: cream ground, terracotta and olive accents,
/// Caprasimo headings and Figtree body.
enum Theme {
    /// A colour with a day and a night value, resolved by AppKit against the appearance in force
    /// when it is drawn — so the app follows Light, Dark or System without any observer of its own.
    private static func dyn(_ light: (Double, Double, Double), _ dark: (Double, Double, Double)) -> Color {
        Color(nsColor: dynNS(light, dark))
    }
    private static func dynNS(_ light: (Double, Double, Double), _ dark: (Double, Double, Double)) -> NSColor {
        NSColor(name: nil) { appearance in
            let night = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = night ? dark : light
            return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        }
    }

    // Day: the cream palette of the panel. Night: the same hues on a warm dark ground.
    static let cream      = dyn((0.961, 0.918, 0.847), (0.118, 0.098, 0.086))   // #f5ead8 / #1e1916
    static let card       = dyn((1.000, 0.973, 0.925), (0.165, 0.137, 0.125))   // #fff8ec / #2a2320
    static let ink        = dyn((0.169, 0.137, 0.125), (0.953, 0.910, 0.839))   // #2b2320 / #f3e8d6
    static let muted      = dyn((0.443, 0.380, 0.337), (0.725, 0.659, 0.588))   // #716156 / #b9a896
    static let line       = dyn((0.890, 0.835, 0.741), (0.290, 0.243, 0.208))   // #e3d5bd / #4a3e35
    static let terra      = dyn((0.741, 0.337, 0.216), (0.851, 0.443, 0.310))   // #bd5637 / #d9714f
    static let olive      = dyn((0.420, 0.490, 0.227), (0.576, 0.647, 0.322))   // #6b7d3a / #93a552
    static let oliveLight = dyn((0.902, 0.918, 0.839), (0.220, 0.251, 0.165))   // #e6ead6 / #38402a
    static let err        = dyn((0.659, 0.227, 0.165), (0.878, 0.478, 0.408))   // #a83a2a / #e07a68

    // Terracotta and olive for text, at 4.5:1 or more on every ground they are written on; terra and olive
    // are for fills, lines and tints. onAccent is the label on a terracotta or olive fill.
    static let terraText  = dyn((0.639, 0.271, 0.165), (0.882, 0.471, 0.337))   // #a3452a / #e17856
    static let oliveText  = dyn((0.337, 0.396, 0.180), (0.620, 0.694, 0.365))   // #56652e / #9eb15d
    static let onAccent   = dyn((1.000, 1.000, 1.000), (0.118, 0.098, 0.086))   // #ffffff / #1e1916

    // The tint of the controls macOS draws: checkboxes, radio buttons, sliders, progress bars, pop-up buttons and,
    // in light only, segmented pickers (View.segmentedTint). In dark, macOS draws a tint darker than it is given:
    // from the dark terracotta, a checked checkbox came out at 2.5:1 to 2.9:1 on a card, from this one at 3.2:1 to
    // 3.8:1, with its check mark at 3.3:1 or more on it. Text fields keep terra (View.textFieldTint): macOS draws
    // their caret in the tint and their selection from it. In dark, selected text came out at 4.00:1 on a selection
    // drawn from this one, at 4.55:1 from terra, and the caret at 3.49:1 on the field from terra.
    static let controlTint = dyn((0.741, 0.337, 0.216), (1.000, 0.561, 0.388))   // #bd5637 / #ff8f63

    // The tint of the three prominent buttons, Open Settings, Remove… and Quit and finish: the light terracotta in
    // both appearances. From the dark terracotta, macOS draws their label at about 85 % white, 4.4:1 on the fill;
    // from this one 5.0:1. The label stays macOS's own, which is dark on the white bezel of a window that is not key.
    static let prominentTint = dyn((0.741, 0.337, 0.216), (0.741, 0.337, 0.216))   // #bd5637 / #bd5637

    // Badge colours for the write-verification states.
    static let pendingFg  = dyn((0.478, 0.353, 0.071), (0.906, 0.780, 0.478))
    static let pendingBg  = dyn((0.953, 0.890, 0.722), (0.290, 0.239, 0.110))
    static let okFg       = dyn((0.247, 0.373, 0.102), (0.718, 0.831, 0.541))
    static let failFg     = dyn((0.561, 0.165, 0.110), (0.953, 0.627, 0.541))
    static let failBg     = dyn((0.965, 0.835, 0.812), (0.290, 0.149, 0.125))

    /// The window background as an AppKit colour, so the title bar matches the content.
    static let creamNS = dynNS((0.961, 0.918, 0.847), (0.118, 0.098, 0.086))

    /// Caprasimo and Figtree ship inside the app (SIL Open Font License) in the panel's web/fonts folder,
    /// which Info.plist names in ATSApplicationFontsPath; the system faces are only a fallback for a
    /// damaged bundle.
    static func heading(_ size: CGFloat) -> Font {
        NSFont(name: "Caprasimo-Regular", size: size) != nil
            ? .custom("Caprasimo-Regular", size: size)
            : .system(size: size, weight: .semibold, design: .serif)
    }
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Figtree-Bold"
        case .semibold:             face = "Figtree-SemiBold"
        case .medium:               face = "Figtree-Medium"
        default:                    face = "Figtree-Regular"
        }
        return NSFont(name: face, size: size) != nil ? .custom(face, size: size) : .system(size: size, weight: weight)
    }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .monospaced) }

    /// The colour of a one-word speaker status (`PairModel.statusWord`) or link quality
    /// (`PairModel.linkHealth`): the text colour of the apply badge that means the same.
    /// Everything unremarkable is muted.
    static func statusColor(_ word: String) -> Color {
        switch tone(word) {
        case .good:  return okFg
        case .fair:  return pendingFg
        case .poor:  return failFg
        case .plain: return muted
        }
    }

    /// The ground of a badge written in `statusColor(word)`: the ground of the apply badge that means the same.
    static func statusGround(_ word: String) -> Color {
        switch tone(word) {
        case .good:  return oliveLight
        case .fair:  return pendingBg
        case .poor:  return failBg
        case .plain: return muted.opacity(0.13)
        }
    }

    private enum Tone { case good, fair, poor, plain }

    private static func tone(_ word: String) -> Tone {
        switch word {
        case "PLAYING", "EXCELLENT", "GOOD":                                         return .good
        case "BOOTING", "UPDATING", "CALIBRATING", "DIAGNOSING", "SHUTDOWN", "FAIR": return .fair
        case "ERROR", "OFFLINE", "POOR", "DOWN":                                     return .poor
        default:                                                                     return .plain
        }
    }
}
