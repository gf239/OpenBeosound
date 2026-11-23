import AppKit
import Foundation
import WebKit

@MainActor final class PanelWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private let panelURL: URL
    private let autosaveName = "OpenBeosoundPanelWindow"
    private(set) var webView: WKWebView?
    private var errorBox: OpaqueBackgroundView?
    private var errorDetail: NSTextField?

    init(url: URL) {
        panelURL = url
        super.init(window: nil)
    }

    // The window is built in code; there is no nib to decode.
    required init?(coder: NSCoder) { return nil }

    func show() {
        buildWindowIfNeeded()
        activateAppIgnoringOthers()
        window?.makeKeyAndOrderFront(nil)
    }

    func reload() {
        guard let web = webView else { return }
        hideError()
        // A failed provisional navigation leaves no current URL to reload.
        if web.url == nil {
            web.load(panelRequest())
        } else {
            web.reloadFromOrigin()
        }
    }

    // MARK: - Construction

    private func panelRequest() -> URLRequest {
        // The page ships inside the app, so a cached copy from an older build would be a
        // panel that no longer matches the listener behind it.
        URLRequest(url: panelURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    }

    private func buildWindowIfNeeded() {
        guard window == nil else { return }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()   // the page keeps its layout and saved speakers in localStorage
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.applicationNameForUserAgent = "OpenBeosound/\(Version.short)"
        #if DEBUG
        if UICheck.isActive { configuration.userContentController.addUserScript(UICheck.pageProbe) }
        if UICheck.wantsPictures {
            configuration.userContentController.addUserScript(UICheck.trackHush)
            configuration.userContentController.addUserScript(UICheck.pictureMask())
            // A window without a screen counts as hidden, and WebKit all but stops a hidden page's
            // timers. The link charts need them: with this policy they fire once a second.
            configuration.preferences.inactiveSchedulingPolicy = .none
        }
        #endif

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        #if DEBUG
        web.isInspectable = true      // right-click > Inspect Element in development builds
        #endif
        web.allowsBackForwardNavigationGestures = false   // a stray two-finger swipe must not navigate the panel away
        web.underPageBackgroundColor = Theme.creamNS   // the page's own ground in both appearances, so no white flash or white over-scroll
        web.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 860))
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        let panel = ShortcutWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered,
                                   defer: false)
        panel.title = "OpenBeosound — Full panel"
        panel.contentMinSize = NSSize(width: 900, height: 600)
        panel.contentView = container
        panel.isReleasedWhenClosed = false   // the controller outlives the window and reuses it
        panel.tabbingMode = .disallowed
        panel.collectionBehavior.insert(.fullScreenPrimary)
        panel.collectionBehavior.insert(.moveToActiveSpace)   // a menu-bar app must not drag the user to another Space
        panel.delegate = self
        panel.onReload = { [weak self] in self?.reload() }

        webView = web
        window = panel   // set before the autosave name: NSWindowController re-applies its own frame name here

        panel.backgroundColor = Theme.creamNS
        panel.titlebarAppearsTransparent = true
        _ = panel.setFrameAutosaveName(autosaveName)
        if !panel.setFrameUsingName(autosaveName) { panel.center() }

        web.load(panelRequest())
    }

    // MARK: - Error view

    private func buildErrorBox(in container: NSView) -> OpaqueBackgroundView {
        // Added last, so it sits above the web view for the rest of the window's life and
        // later failures only toggle isHidden — re-adding a subview would drop its constraints.
        let box = OpaqueBackgroundView()
        box.translatesAutoresizingMaskIntoConstraints = false

        let headline = NSTextField(labelWithString: "The panel did not load")
        headline.font = .systemFont(ofSize: 15, weight: .semibold)
        headline.alignment = .center

        let detail = NSTextField(wrappingLabelWithString: "")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        let retry = NSButton(title: "Retry", target: self, action: #selector(retryTapped(_:)))
        retry.keyEquivalent = "\r"

        let stack = NSStackView(views: [headline, detail, retry])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        box.addSubview(stack)
        container.addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            box.topAnchor.constraint(equalTo: container.topAnchor),
            box.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            detail.widthAnchor.constraint(equalToConstant: 420),
        ])

        errorDetail = detail
        errorBox = box
        return box
    }

    private func showError(_ message: String) {
        guard let container = window?.contentView else { return }
        let box = errorBox ?? buildErrorBox(in: container)
        errorDetail?.stringValue = "\(message)\n\(panelURL.scheme ?? "http")://\(panelURL.host ?? "127.0.0.1"):\(panelURL.port ?? 0)"
        box.isHidden = false
        AppLog.shared.add("Panel did not load: \(message)", .error)
    }

    private func hideError() {
        errorBox?.isHidden = true
    }

    @objc private func retryTapped(_ sender: NSButton) {
        reload()
    }

    // MARK: - Navigation

    private func isPanelOrigin(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        let panelDefaultPort = panelURL.scheme?.lowercased() == "https" ? 443 : 80
        return scheme == panelURL.scheme?.lowercased()
            && host == panelURL.host?.lowercased()
            && (url.port ?? defaultPort) == (panelURL.port ?? panelDefaultPort)
    }

    private func openExternally(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" else {
            AppLog.shared.add("Panel: blocked navigation to \(url.absoluteString)", .warn)
            return
        }
        if !NSWorkspace.shared.open(url) {
            AppLog.shared.add("Panel: could not hand \(url.absoluteString) to the browser", .warn)
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.scheme?.lowercased() == "about" || isPanelOrigin(url) {
            decisionHandler(.allow)
            return
        }
        // Navigating the panel away from our listener would strand the window on a page it
        // cannot get back from, so anything else is handed to the user's browser.
        decisionHandler(.cancel)
        openExternally(url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hideError()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showError(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Reloading on our own could loop; a blank window claiming to be the panel would lie.
        showError("The page stopped responding.")
    }

    // MARK: - Page dialogs

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { openExternally(url) }
        return nil
    }

    /// The page confirms every destructive write with confirm(); without these handlers
    /// WKWebView answers false silently and half the panel would quietly stop working.
    private func jsAlert(_ message: String) -> NSAlert {
        let alert = NSAlert()
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 140, let cut = text.firstIndex(of: "\n") {
            alert.messageText = String(text[..<cut])
            alert.informativeText = String(text[text.index(after: cut)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            alert.messageText = text.isEmpty ? "OpenBeosound" : text
        }
        return alert
    }

    private func presentSheet(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let host = window, host.isVisible else {
            completion(alert.runModal())
            return
        }
        alert.beginSheetModal(for: host, completionHandler: completion)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = jsAlert(message)
        alert.addButton(withTitle: "OK")
        presentSheet(alert) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = jsAlert(message)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        presentSheet(alert) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = jsAlert(prompt)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        presentSheet(alert) { completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

}
