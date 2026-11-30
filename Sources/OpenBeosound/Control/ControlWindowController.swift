import AppKit
import Foundation

/// The Control window: the same view as the menu bar popover, in a window that stays open.
@MainActor final class ControlWindowController: NSWindowController {
    private let autosaveName = "OpenBeosoundControlWindow"
    static let minimumContent = NSSize(width: 360, height: 420)

    init(content: NSView) {
        let fitting = content.fittingSize
        let size = NSSize(width: max(fitting.width, 380), height: max(fitting.height, 520))
        let host = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable],
                            backing: .buffered,
                            defer: false)
        host.title = "OpenBeosound — Control"
        content.autoresizingMask = [.width, .height]
        host.contentView = content
        host.contentMinSize = Self.minimumContent
        host.isReleasedWhenClosed = false
        host.tabbingMode = .disallowed
        host.collectionBehavior.insert(.moveToActiveSpace)
        super.init(window: host)

        host.backgroundColor = Theme.creamNS
        host.titlebarAppearsTransparent = true
        _ = host.setFrameAutosaveName(autosaveName)
        if !host.setFrameUsingName(autosaveName) { host.center() }
    }

    required init?(coder: NSCoder) { return nil }

    func show() {
        activateAppIgnoringOthers()
        window?.makeKeyAndOrderFront(nil)
    }
}
