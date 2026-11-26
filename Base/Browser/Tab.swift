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
    /// Set when the last navigation failed; the page area shows an error page instead of the web view.
    var loadError: PageLoadError?
    /// True once an https page finished loading with insecure (http) resources mixed in.
    var hasMixedContent = false
    /// Address of the link under the pointer, shown in the status bubble.
    var hoveredLink: String?
    /// True while a navigation the user asked for (typed address, back, reload) is on its way.
    /// The address field then shows where it is heading, without vouching for the connection yet.
    private(set) var showsPendingURL = false
    /// True while Chromium's developer tools are open for this tab. (WebKit's inspector keeps its own state.)
    private(set) var hasDevTools = false

    @ObservationIgnored private(set) var webView: WKWebView?
    /// The page when Chromium is the engine; `webView` stays nil then.
    @ObservationIgnored private(set) var page: ChromiumPage?
    @ObservationIgnored private var pageDelegate: ChromiumTabDelegate?
    /// Saved when the tab is suspended or restored from disk; applied when the web view is recreated.
    @ObservationIgnored var pendingInteractionState: Data?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var webDelegate: TabWebDelegate?
    @ObservationIgnored weak var owner: BrowserStore?
    /// Keeps a page from burying the user in dialogs or launching other apps over and over.
    @ObservationIgnored var prompts = PagePromptGate()
    /// Set from the moment a main-frame navigation is allowed until it commits or fails.
    @ObservationIgnored private var isNavigationPending = false
    @ObservationIgnored private var userStartedNavigation = false
    @ObservationIgnored private var committedHost: String?
    /// Session state from the last time it was read, reused by saves while nothing has changed.
    @ObservationIgnored private var cachedInteractionState: Data?
    @ObservationIgnored private var interactionStateIsStale = true
    /// Back/forward steps Chromium's page doesn't have (see "Saved history"): the ones before and
    /// after the page it started with, nearest last and nearest first.
    @ObservationIgnored private(set) var savedBack: [TabHistoryEntry] = []
    @ObservationIgnored private(set) var savedForward: [TabHistoryEntry] = []
    /// Set when the page's own list has been copied into the saved steps (quitting): it isn't counted twice.
    @ObservationIgnored private var pageHistoryKept = false

    /// True when no web view is alive (never loaded, or discarded to save memory).
    private(set) var isSuspended = true

    init(
        id: UUID = UUID(), profileID: UUID, url: URL?, title: String = "", lastActiveAt: Date = .now,
        interactionState: Data? = nil, history: TabHistory? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.lastActiveAt = lastActiveAt
        self.pendingInteractionState = interactionState
        if let history, url != nil {
            savedBack = history.back
            savedForward = history.forward
        }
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
            // State saved before anything loaded restores to an empty tab: load the address instead.
            if webView.backForwardList.currentItem == nil, let url { beginUserNavigation(); Tab.start(url, in: webView) }
        } else if let url {
            beginUserNavigation()
            Tab.start(url, in: webView)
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

    /// Returns the live Chromium page, creating it (and loading the tab's address) if needed.
    func ensurePage(profilePath: String?) -> ChromiumPage {
        if let page { return page }
        let page = ChromiumPage(profilePath: profilePath)
        attach(page)
        if let url {
            beginUserNavigation()
            page.loadAddress(url.absoluteString)
        }
        // The new page has been nowhere yet; Back and Forward are for the steps saved earlier.
        pageHistoryChanged(canGoBack: false, canGoForward: false)
        return page
    }

    /// Takes over a page, either a new one or one Chromium is about to fill (a pop-up).
    func attach(_ page: ChromiumPage) {
        let delegate = ChromiumTabDelegate(tab: self)
        pageDelegate = delegate
        page.delegate = delegate
        // The tools can also close by themselves, or with the page.
        page.devToolsHandler = { [weak self] isOpen in self?.hasDevTools = isOpen }
        self.page = page
        pageHistoryKept = false
        isSuspended = false
    }

    /// Discards the web view to reclaim memory, keeping history so it can be restored.
    func suspend() {
        if let page {
            // Chromium can't hand over a page's history to restore later: the list of addresses is
            // kept instead, for Back and Forward to step through (see "Saved history").
            keepLiveSteps()
            endNavigation()
            // While the page can still say so and the window is still around it.
            owner?.endPageFullscreen(of: page)
            page.delegate = nil
            page.view.removeFromSuperview()
            page.close()
            self.page = nil
            pageDelegate = nil
            isSuspended = true
            isLoading = false
            hoveredLink = nil
            pageHistoryChanged(canGoBack: false, canGoForward: false)
            return
        }
        guard let webView else { return }
        pendingInteractionState = Tab.archive(webView.interactionState)
        cachedInteractionState = nil
        interactionStateIsStale = true
        endNavigation()
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        webDelegate = nil
        isSuspended = true
        isLoading = false
        hoveredLink = nil
    }

    func load(_ url: URL) {
        self.url = url
        loadError = nil
        beginUserNavigation()
        if let page { page.loadAddress(url.absoluteString) }
        if let webView { Tab.start(url, in: webView) }
    }

    /// Tries the failed page again (or reloads after a crash).
    func retryAfterError() {
        guard let error = loadError else { return }
        loadError = nil
        if error.kind != .crashed, let url = error.url { load(url) } else { reload() }
    }

    /// Drops the error page and returns to the page that was showing before the failed navigation.
    func dismissError() {
        loadError = nil
        if let current = webView?.url ?? page?.address.flatMap(URL.init(string:)) { url = current }
    }

    /// How trustworthy the connection to the current page is, for the address field icon.
    var security: PageSecurity {
        guard let url else { return .unknown }
        // A page that failed to load has no connection to vouch for.
        if let loadError { return loadError.kind == .insecure ? .notSecure : .unknown }
        // Nothing has arrived from the new address yet, so there is no connection to vouch for.
        if showsPendingURL { return .unknown }
        switch url.scheme?.lowercased() {
        case "https": return hasMixedContent ? .notSecure : .secure
        case "http": return ["localhost", "127.0.0.1"].contains(url.host() ?? "") ? .local : .notSecure
        case "file", "about", "webkit-extension", "chrome", "devtools": return .local
        default: return .unknown
        }
    }

    func goBack() {
        if let page {
            if page.canGoBack {
                userStartedNavigation = true
                page.goBack()
            } else {
                stepIntoSavedHistory(back: true)
            }
        }
        guard let webView, webView.canGoBack else { return }
        userStartedNavigation = true
        webView.goBack()
    }

    func goForward() {
        if let page {
            if page.canGoForward {
                userStartedNavigation = true
                page.goForward()
            } else {
                stepIntoSavedHistory(back: false)
            }
        }
        guard let webView, webView.canGoForward else { return }
        userStartedNavigation = true
        webView.goForward()
    }

    func reload() {
        page?.reload()
        webView?.reload()
    }

    func stopLoading() {
        page?.stopLoading()
        webView?.stopLoading()
    }

    var record: TabRecord {
        TabRecord(
            id: id, url: url, title: title, lastActiveAt: lastActiveAt, interactionState: interactionState(fresh: true), history: history
        )
    }

    /// What a periodic save writes: like `record`, but a tab that hasn't navigated since the last
    /// save reuses the state it already has instead of asking WebKit to serialise it again.
    /// The visible tab is always read fresh, since scrolling and typing change its state.
    func recordForAutosave(isVisible: Bool) -> TabRecord {
        TabRecord(
            id: id, url: url, title: title, lastActiveAt: lastActiveAt, interactionState: interactionState(fresh: isVisible), history: history
        )
    }

    private func interactionState(fresh: Bool) -> Data? {
        guard let webView else { return pendingInteractionState }
        // Nothing has loaded yet: an empty state would restore to a blank tab, so save none
        // and let the address be loaded again instead.
        guard webView.backForwardList.currentItem != nil else { return nil }
        if fresh || interactionStateIsStale {
            cachedInteractionState = Tab.archive(webView.interactionState)
            interactionStateIsStale = false
        }
        return cachedInteractionState
    }

    // MARK: Saved history
    // WebKit hands over a page's whole back/forward list to save and put back. Chromium only lets
    // the list be read. So when a Chromium page goes away (the tab is suspended, the app quits, the
    // tab is closed and reopened, or moved to another profile) the tab keeps the list as addresses
    // and titles, and steps through it itself: once Chromium's own list runs out, Back and Forward
    // load the next saved address in a page started over. Scroll position and form contents of
    // those pages don't come back; the pages are loaded again.

    /// The whole list: the saved steps around whatever the live page holds.
    private var history: TabHistory? {
        guard let url else { return nil }
        let live = liveSteps()
        return TabHistory(back: savedBack + live.back, current: TabHistoryEntry(url: url, title: title), forward: live.forward + savedForward)
    }

    /// Quitting: the page is about to close, and Chromium's list with it. The tab keeps a copy.
    func keepPageHistory() {
        guard page != nil, !pageHistoryKept else { return }
        keepLiveSteps()
        pageHistoryKept = true
    }

    /// Moves what Chromium's own list holds into the saved steps.
    private func keepLiveSteps() {
        let live = liveSteps()
        savedBack = Array((savedBack + live.back).suffix(TabHistory.sideLimit))
        savedForward = Array((live.forward + savedForward).prefix(TabHistory.sideLimit))
    }

    /// What Chromium's own list holds on either side of the page that is showing.
    private func liveSteps() -> (back: [TabHistoryEntry], forward: [TabHistoryEntry]) {
        guard !pageHistoryKept, let history = page?.history, history.entries.indices.contains(history.currentIndex) else { return ([], []) }
        func steps(_ entries: ArraySlice<ChromiumHistoryEntry>) -> [TabHistoryEntry] {
            entries.compactMap { TabHistoryEntry(address: $0.address, title: $0.title) }
        }
        return (steps(history.entries[..<history.currentIndex]), steps(history.entries[(history.currentIndex + 1)...]))
    }

    /// Chromium reported how far its own list reaches from the page that is showing.
    func pageHistoryChanged(canGoBack liveBack: Bool, canGoForward liveForward: Bool) {
        // A page with somewhere to go back to has gone somewhere new since it was started, and
        // going somewhere new is what empties the forward list.
        if liveBack, !pageHistoryKept {
            savedForward = []
            // And what WebKit saved for this tab describes a page it has now left.
            if page != nil { pendingInteractionState = nil }
        }
        canGoBack = liveBack || !savedBack.isEmpty
        canGoForward = liveForward || !savedForward.isEmpty
    }

    /// Chromium's own list has run out in this direction, but saved steps remain: loads the nearest
    /// one in a page started over. What Chromium held joins the saved steps on the other side, so
    /// the way back to it stays open.
    private func stepIntoSavedHistory(back: Bool) {
        guard let page, let url, let target = back ? savedBack.last : savedForward.first else { return }
        let live = liveSteps()
        let current = TabHistoryEntry(url: url, title: title)
        if back {
            savedBack.removeLast()
            savedForward = [current] + live.forward + savedForward
        } else {
            savedForward.removeFirst()
            savedBack += live.back + [current]
        }
        self.url = target.url
        title = target.title
        loadError = nil
        beginUserNavigation()
        page.restart(withAddress: target.url.absoluteString)
        pageHistoryChanged(canGoBack: false, canGoForward: false)
    }

    // MARK: Navigation state
    // WebKit reports the address a page is *heading to* as soon as a navigation starts. A page can
    // start one that never arrives and keep showing its own content, so the address field only
    // follows along for navigations the user started; everything else waits for the page to commit.

    /// A main-frame navigation was allowed to go ahead.
    func navigationRequested() {
        isNavigationPending = true
    }

    /// The web view's `url` changed.
    func webViewURLChanged(to newURL: URL?) {
        guard let newURL else { return }
        if isNavigationPending, !userStartedNavigation {
            // Jumping to an anchor on the same page never commits; it is safe to show right away.
            guard let url, Tab.withoutFragment(newURL) == Tab.withoutFragment(url) else { return }
            isNavigationPending = false
        }
        url = newURL
    }

    /// `keepsError`: the error page stays up unless the user started this navigation (Chromium,
    /// which takes it down once something else arrives instead).
    func navigationStarted(keepsError: Bool = false) {
        isNavigationPending = true
        showsPendingURL = userStartedNavigation
        if !keepsError || userStartedNavigation { loadError = nil }
        hoveredLink = nil
    }

    func navigationCommitted(to committedURL: URL?, hasOnlySecureContent: Bool = true) {
        endNavigation()
        interactionStateIsStale = true
        prompts.reset()
        // Steps saved under Chromium mean nothing to WebKit, which keeps its own list from here on.
        if webView != nil { (savedBack, savedForward) = ([], []) }
        if let committedURL { url = committedURL }
        hasMixedContent = url?.scheme == "https" && !hasOnlySecureContent
        let host = url?.host()
        if host != committedHost {
            // The icon belongs to the previous site.
            favicon = isPrivate ? nil : FaviconLoader.shared.cached(for: url)
            committedHost = host
        }
    }

    /// `currentURL` is the page still showing, for when the failure isn't worth an error page
    /// (a download, a cancelled load).
    func navigationFailed(_ error: any Error, currentURL: URL?) {
        endNavigation()
        guard let failure = PageLoadError(error: error, url: url) else {
            if let currentURL { url = currentURL }
            return
        }
        if !isPrivate { NSLog("Base: page failed to load (\(failure.detail)) \(failure.url?.host() ?? "")") }
        loadError = failure
        if let failedURL = failure.url { url = failedURL }
    }

    func securityChanged(hasOnlySecureContent: Bool) {
        guard !isNavigationPending else { return }
        hasMixedContent = url?.scheme == "https" && !hasOnlySecureContent
    }

    private var isPrivate: Bool { owner?.isPrivate == true }

    func beginUserNavigation() {
        userStartedNavigation = true
        showsPendingURL = true
    }

    func endNavigation() {
        isNavigationPending = false
        userStartedNavigation = false
        showsPendingURL = false
    }

    private static func withoutFragment(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.string ?? url.absoluteString
    }

    // MARK: Private

    private func observe(_ webView: WKWebView) {
        observations = [
            webView.observe(\.title) { [weak self] wv, _ in
                MainActor.assumeIsolated { if let t = wv.title, !t.isEmpty { self?.title = t } }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.webViewURLChanged(to: wv.url) }
            },
            webView.observe(\.isLoading) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = wv.isLoading
                    // However the load ended, nothing is pending any more.
                    if !wv.isLoading { self?.endNavigation() }
                }
            },
            webView.observe(\.hasOnlySecureContent) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.securityChanged(hasOnlySecureContent: wv.hasOnlySecureContent) }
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

    /// Local files need read access to their folder so pages can load their own images and scripts.
    private static func start(_ url: URL, in webView: WKWebView) {
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    func didCommitNavigation() {
        guard let webView else { return }
        navigationCommitted(to: webView.url, hasOnlySecureContent: webView.hasOnlySecureContent)
        let zoom = ZoomStore.shared.zoom(for: webView.url)
        if abs(webView.pageZoom - zoom) > 0.001 { webView.pageZoom = zoom }
    }

    func didCrash() {
        if !isPrivate { NSLog("Base: web content process terminated for \(url?.host() ?? "a tab")") }
        endNavigation()
        isLoading = false
        loadError = .crashed(url: url)
    }

    func didFinishNavigation() {
        guard let webView else { return }
        interactionStateIsStale = true
        securityChanged(hasOnlySecureContent: webView.hasOnlySecureContent)
        owner?.didFinishNavigation(in: self)
        let host = webView.url?.host()
        Task {
            guard let image = await FaviconLoader.shared.favicon(for: webView, isPrivate: isPrivate) else { return }
            // A slow answer must not land on the next site the tab went to.
            if self.webView?.url?.host() == host { favicon = image }
        }
    }

    /// `interactionState` is opaque but is `NSData` on macOS, so it can be persisted as-is.
    private static func archive(_ state: Any?) -> Data? {
        state as? Data
    }

    /// Present as Safari so sites serve their modern experience to WebKit.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
}

enum PageSecurity {
    /// Encrypted, and everything on the page was loaded securely.
    case secure
    /// Plain http, a certificate problem, or insecure content mixed into a secure page.
    case notSecure
    /// On this Mac: files, localhost, built-in pages.
    case local
    case unknown
}
