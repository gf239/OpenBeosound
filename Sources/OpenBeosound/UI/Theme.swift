import AppKit
import Foundation
import SwiftUI

/// The panel's design language, in native form: cream ground, terracotta and olive accents,
/// Caprasimo headings and Figtree body when those fonts are installed, otherwise the system face.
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
    static let card       = dyn((0.996, 0.980, 0.941), (0.165, 0.137, 0.125))   // #fefaf0 / #2a2320
    static let ink        = dyn((0.153, 0.129, 0.110), (0.953, 0.910, 0.839))   // #27211c / #f3e8d6
    static let muted      = dyn((0.478, 0.416, 0.369), (0.702, 0.635, 0.569))   // #7a6a5e / #b3a291
    static let line       = dyn((0.851, 0.788, 0.678), (0.290, 0.243, 0.208))   // #d9c9ad / #4a3e35
    static let terra      = dyn((0.760, 0.349, 0.227), (0.851, 0.443, 0.310))   // #c2593a / #d9714f
    static let terraDark  = dyn((0.647, 0.286, 0.180), (0.760, 0.349, 0.227))
    static let olive      = dyn((0.420, 0.490, 0.227), (0.576, 0.647, 0.322))   // #6b7d3a / #93a552
    static let oliveLight = dyn((0.898, 0.914, 0.831), (0.220, 0.251, 0.165))   // #e6ead6 / #38402a
    static let err        = dyn((0.659, 0.227, 0.157), (0.878, 0.478, 0.408))   // #a83a2a / #e07a68
    static let warn       = dyn((0.663, 0.478, 0.098), (0.851, 0.643, 0.255))   // #a97a19 / #d9a441

    // Badge colours for the write-verification states.
    static let pendingFg  = dyn((0.478, 0.353, 0.071), (0.906, 0.780, 0.478))
    static let pendingBg  = dyn((0.953, 0.890, 0.722), (0.290, 0.239, 0.110))
    static let okFg       = dyn((0.247, 0.373, 0.102), (0.718, 0.831, 0.541))
    static let failFg     = dyn((0.561, 0.165, 0.110), (0.953, 0.627, 0.541))
    static let failBg     = dyn((0.965, 0.835, 0.812), (0.290, 0.149, 0.125))

    /// The window background as an AppKit colour, so the title bar matches the content.
    static let creamNS = dynNS((0.961, 0.918, 0.847), (0.118, 0.098, 0.086))

    /// Caprasimo and Figtree ship inside the app (SIL Open Font License), registered through the
    /// bundle's Fonts folder; the system faces are only a fallback for a damaged bundle.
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

    /// One-word speaker status → colour, matching the panel's badges.
    static func statusColor(_ word: String) -> Color {
        switch word {
        case "PLAYING":                          return olive
        case "PAUSED", "IDLE", "MUTED":          return muted
        case "STANDBY":                          return muted
        case "BOOTING", "UPDATING", "CALIBRATING", "DIAGNOSING": return warn
        case "ERROR", "OFFLINE":                 return err
        case "CHECKING":                         return muted
        default:                                  return muted
        }
    }
}
