import AppKit
import Observation
import WebKit

/// A browser tab. The `WKWebView` is created lazily and can be discarded (suspended)
/// to free memory; navigation history survives through `interactionState`.
@Observable
final class Tab: Identifiable {
    let id: UUID
    let profileID: UUID
    var url: URL?
    var title: String
    var favicon: NSImage?
    var isLoading = false
    var estimatedProgress: Double = 0
    var canGoBack = false
    var canGoForward = false
    var lastActiveAt: Date

    @ObservationIgnored private(set) var webView: WKWebView?
    /// Saved when the tab is suspended or restored from disk; applied when the web view is recreated.
    @ObservationIgnored var pendingInteractionState: Data?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var webDelegate: TabWebDelegate?
    @ObservationIgnored weak var owner: BrowserStore?

    /// True when no web view is alive (never loaded, or discarded to save memory).
    private(set) var isSuspended = true

    init(id: UUID = UUID(), profileID: UUID, url: URL?, title: String = "", lastActiveAt: Date = .now, interactionState: Data? = nil) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.lastActiveAt = lastActiveAt
        self.pendingInteractionState = interactionState
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url?.host() ?? "New Tab"
    }

    // MARK: Web view lifecycle

    /// Returns the live web view, creating (and restoring) it if needed.
    func ensureWebView(configuration: () -> WKWebViewConfiguration) -> WKWebView {
        if let webView { return webView }
        let webView = BrowserWebView(frame: .zero, configuration: configuration())
        attach(webView)
        if let state = pendingInteractionState {
            webView.interactionState = state
        } else if let url {
            webView.load(URLRequest(url: url))
        }
        pendingInteractionState = nil
        return webView
    }

    /// Adopts a web view WebKit created for us (e.g. `window.open` / target=_blank).
    func attach(_ webView: WKWebView) {
        let delegate = TabWebDelegate(tab: self)
        webDelegate = delegate
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        webView.customUserAgent = Tab.userAgent
        (webView as? BrowserWebView)?.tab = self
        self.webView = webView
        isSuspended = false
        observe(webView)
    }

    /// Discards the web view to reclaim memory, keeping history so it can be restored.
    func suspend() {
        guard let webView else { return }
        pendingInteractionState = Tab.archive(webView.interactionState)
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        webDelegate = nil
        isSuspended = true
        isLoading = false
    }

    func load(_ url: URL) {
        self.url = url
        webView?.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }
    func stopLoading() { webView?.stopLoading() }

    var record: TabRecord {
        TabRecord(
            id: id,
            url: url,
            title: title,
            lastActiveAt: lastActiveAt,
            interactionState: webView.flatMap { Tab.archive($0.interactionState) } ?? pendingInteractionState
        )
    }

    // MARK: Private

    private func observe(_ webView: WKWebView) {
        observations = [
            webView.observe(\.title) { [weak self] wv, _ in
                MainActor.assumeIsolated { if let t = wv.title, !t.isEmpty { self?.title = t } }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                MainActor.assumeIsolated { if let u = wv.url { self?.url = u } }
            },
            webView.observe(\.isLoading) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.isLoading = wv.isLoading }
            },
            webView.observe(\.estimatedProgress) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.estimatedProgress = wv.estimatedProgress }
            },
            webView.observe(\.canGoBack) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoForward = wv.canGoForward }
            },
        ]
    }

    fileprivate func didFinishNavigation() {
        guard let webView else { return }
        owner?.didFinishNavigation(in: self)
        Task { favicon = await FaviconLoader.shared.favicon(for: webView) ?? favicon }
    }

    /// `interactionState` is opaque but is `NSData` on macOS, so it can be persisted as-is.
    private static func archive(_ state: Any?) -> Data? {
        state as? Data
    }

    /// Present as Safari so sites serve their modern experience to WebKit.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
}

/// Bridges WebKit delegate callbacks back to the tab / store.
private final class TabWebDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var tab: Tab?

    init(tab: Tab) { self.tab = tab }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tab?.didFinishNavigation()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        // ⌘-click / middle-click → background tab.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2,
           let url = navigationAction.request.url, let tab {
            tab.owner?.openTab(url: url, select: navigationAction.modifierFlags.contains(.shift), after: tab)
            return (.cancel, preferences)
        }
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        return (.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    // target=_blank / window.open
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let tab, let store = tab.owner else { return nil }
        let newWebView = BrowserWebView(frame: .zero, configuration: configuration)
        store.adoptTab(webView: newWebView, url: navigationAction.request.url, after: tab)
        return newWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab else { return }
        tab.owner?.close(tab)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? ""
        alert.informativeText = message
        alert.runModal()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? ""
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
}
