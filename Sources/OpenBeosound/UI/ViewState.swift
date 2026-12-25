import SwiftUI

/// SwiftUI's `State`, used as `@ViewState`. The macOS 27 SDK also declares a macro named `State`, whose implementation
/// ships only with Xcode, so `@State` does not compile with the Command Line Tools alone. The alias names the type.
typealias ViewState = SwiftUI.State
