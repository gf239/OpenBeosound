import AppKit
import Foundation
import WebKit

// The full panel is the web page in web/, hosted in a WKWebView and served by the app's loopback
// listener. Nothing is injected into the page; what it expects from a browser (JavaScript dialogs,
// links that leave the app) is provided by the host.

/// Ordering a window front is not enough under the accessory (menu-bar-only) activation
/// policy — without an explicit activation the window appears behind the frontmost app.
@MainActor func activateAppIgnoringOthers() {
    // Soft-deprecated on macOS 14 in favour of activate(), but the cooperative variant
    // declines to steal focus when the app is not already active, which is precisely the
    // case we open these windows in (a click on the menu-bar item).
    NSApp.activate(ignoringOtherApps: true)
}

/// Fills itself with the window background. A dynamic NSColor resolves against the view's
/// effective appearance at draw time, so this follows light/dark without any observer, and
/// it is opaque — a visual-effect view would let the failed page show through the message.
@MainActor final class OpaqueBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

/// The panel window's own shortcuts: cmd-R reloads the page, cmd-W closes the window. Menu-bar-only
/// mode hides the app's menu, so the window handles them itself.
@MainActor final class ShortcutWindow: NSWindow {
    var onReload: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command], key == "r" {
            onReload?()
            return true
        }
        if flags == [.command], key == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
