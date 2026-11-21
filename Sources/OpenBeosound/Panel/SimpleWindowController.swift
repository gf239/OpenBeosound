import AppKit
import Foundation

@MainActor final class SimpleWindowController: NSWindowController {
    private let autosaveName = "OpenBeosoundControlWindow"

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
        host.contentMinSize = NSSize(width: 360, height: 420)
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
