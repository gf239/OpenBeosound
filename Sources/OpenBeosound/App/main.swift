import AppKit
import Foundation

// Top-level code is not main-actor isolated in the Swift 5 language mode, but it runs on the main
// thread before anything else exists, so assuming that isolation here is sound rather than a shortcut.
// The delegate is a global because NSApplication holds its delegate weakly.
let appDelegate: AppDelegate = MainActor.assumeIsolated { AppDelegate() }

MainActor.assumeIsolated {
    let application = NSApplication.shared
    application.delegate = appDelegate
    #if DEBUG
    if UICheck.isActive { UICheck.begin(appDelegate) }
    #endif
    application.run()
}
