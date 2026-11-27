import AppKit
import Observation

/// A browser tab. Its Chromium page is created lazily and can be discarded (suspended) to free
/// memory; back/forward history survives as a list of addresses (see "Saved history").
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
    /// Set when the last navigation failed; the page area shows an error page instead of the page.
    var loadError: PageLoadError?
    /// True once an https page finished loading with insecure (http) resources mixed in.
    var hasMixedContent = false
    /// Address of the link under the pointer, shown in the status bubble.
    var hoveredLink: String?
    /// True while a navigation the user asked for (typed address, back, reload) is on its way.
    /// The address field then shows where it is heading, without vouching for the connection yet.
    private(set) var showsPendingURL = false
    /// True while Chromium's developer tools are open for this tab.
    private(set) var hasDevTools = false
    /// Set while the tab is pinned to its space: the page it goes back to (see "Pinned page").
    var pinnedPage: PinnedPage?

    @ObservationIgnored private(set) var page: ChromiumPage?
    @ObservationIgnored private var pageDelegate: ChromiumTabDelegate?
    @ObservationIgnored weak var owner: BrowserStore?
    /// Keeps a page from burying the user in dialogs or launching other apps over and over.
    @ObservationIgnored var prompts = PagePromptGate()
    /// Set from the moment a main-frame navigation starts until it commits or fails.
    @ObservationIgnored private var isNavigationPending = false
    @ObservationIgnored private var userStartedNavigation = false
    @ObservationIgnored private var committedHost: String?
    /// Back/forward steps Chromium's page doesn't have (see "Saved history"): the ones before and
    /// after the page it started with, nearest last and nearest first.
    @ObservationIgnored private(set) var savedBack: [TabHistoryEntry] = []
    @ObservationIgnored private(set) var savedForward: [TabHistoryEntry] = []
    /// Set when the page's own list has been copied into the saved steps (quitting): it isn't counted twice.
    @ObservationIgnored private var pageHistoryKept = false
    /// True once the user has given the page that is showing something it would lose (see "Unsent input").
    @ObservationIgnored private(set) var hasUnsentInput = false
    /// True once any document this page has shown took input.
    @ObservationIgnored private var pageHasTakenInput = false

    /// True when no page is alive (never loaded, or discarded to save memory).
    private(set) var isSuspended = true

    init(id: UUID = UUID(), profileID: UUID, url: URL?, title: String = "", lastActiveAt: Date = .now, history: TabHistory? = nil) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.lastActiveAt = lastActiveAt
        if let history, url != nil {
            savedBack = history.back
            savedForward = history.forward
        }
    }

    /// A tab as the session file (or a tab being moved to another profile) describes it.
    convenience init(record: TabRecord, profileID: UUID) {
        self.init(
            id: record.id, profileID: profileID, url: record.url, title: record.title, lastActiveAt: record.lastActiveAt, history: record.history
        )
        pinnedPage = record.pinnedPage
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url?.host() ?? "New Tab"
    }

    // MARK: Page lifecycle

    /// Returns the live Chromium page, creating it (and loading the tab's address) if needed. Nil
    /// while Chromium isn't running (the unit tests): the tab then stays unloaded.
    func ensurePage(profilePath: String?) -> ChromiumPage? {
        if let page { return page }
        guard ChromiumRuntime.isRunning else { return nil }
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
        forgetInput()
    }

    /// Discards the page to reclaim memory, keeping history so it can be restored.
    func suspend() {
        guard let page else { return }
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
        forgetInput()
        pageHistoryChanged(canGoBack: false, canGoForward: false)
    }

    func load(_ url: URL) {
        self.url = url
        loadError = nil
        beginUserNavigation()
        page?.loadAddress(url.absoluteString)
    }

    /// Tries the failed page again (or reloads after a crash).
    func retryAfterError() {
        guard let error = loadError else { return }
        loadError = nil
        if error.kind != .crashed, let url = error.url { load(url) } else { reload() }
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
        case "file", "about", "chrome", "devtools": return .local
        default: return .unknown
        }
    }

    func goBack() {
        guard let page else { return }
        if page.canGoBack {
            userStartedNavigation = true
            page.goBack()
        } else {
            stepIntoSavedHistory(back: true)
        }
    }

    func goForward() {
        guard let page else { return }
        if page.canGoForward {
            userStartedNavigation = true
            page.goForward()
        } else {
            stepIntoSavedHistory(back: false)
        }
    }

    func reload() {
        page?.reload()
    }

    func stopLoading() {
        page?.stopLoading()
    }

    var record: TabRecord {
        TabRecord(id: id, url: url, title: title, lastActiveAt: lastActiveAt, history: history, pinnedPage: pinnedPage)
    }

    /// The record as its place in the session file keeps it: with the tab's profile when that isn't
    /// `placeProfileID`, the profile of the space it is in (nil for a favorite, which is in none).
    func record(in placeProfileID: UUID?) -> TabRecord {
        var record = record
        if profileID != placeProfileID { record.profileID = profileID }
        return record
    }

    // MARK: Pinned page
    // A tab pinned to its space keeps the page it was pinned on. Browsing away from it is fine (the
    // sidebar marks the row with a "/"), and the tab can be taken back there at any time. When its
    // page is put away (the × on its row) it starts over there, the way Arc's pinned tabs do.

    /// True when the tab is pinned to its space and showing some other page.
    var hasLeftPinnedPage: Bool {
        guard let pinnedPage else { return false }
        return !pinnedPage.matches(url)
    }

    /// Loads the pinned page in the live page, keeping Back and Forward.
    func goToPinnedPage() {
        guard let pinnedPage else { return }
        if page == nil {
            startOverAtPinnedPage()
        } else {
            title = pinnedPage.title
            load(pinnedPage.url)
        }
    }

    /// For a tab with no page: it shows the pinned page's address and title, with nothing to go back
    /// or forward to, and loads it when next selected.
    func startOverAtPinnedPage() {
        guard let pinnedPage, page == nil else { return }
        if pinnedPage.url.host() != url?.host() {
            favicon = nil
            committedHost = nil
        }
        url = pinnedPage.url
        title = pinnedPage.title
        loadError = nil
        hasMixedContent = false
        savedBack = []
        savedForward = []
        pageHistoryChanged(canGoBack: false, canGoForward: false)
    }

    // MARK: Saved history
    // Chromium lets a page's back/forward list be read, but not handed to a new page. So when a page
    // goes away (the tab is suspended, the app quits, the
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
        if liveBack, !pageHistoryKept { savedForward = [] }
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
        // The page starts over: nothing of what the old one held comes back.
        forgetInput()
        pageHistoryChanged(canGoBack: false, canGoForward: false)
    }

    // MARK: Navigation state
    // A page can start a navigation that never arrives and keep showing its own content, so the
    // address field only shows where a navigation is heading when the user started it; the lock
    // and everything else wait for the page to commit.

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
        prompts.reset()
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

    func didCrash() {
        if !isPrivate { NSLog("Base: web content process terminated for \(url?.host() ?? "a tab")") }
        endNavigation()
        isLoading = false
        loadError = .crashed(url: url)
        // Whatever was typed went with the process; there is nothing left to keep the page for.
        forgetInput()
    }

    // MARK: Unsent input
    // A suspended tab loads its address again when it is selected, so anything typed into the page
    // and not sent yet (a half-written message, a form) would be gone. A tab the user has typed in
    // is therefore never suspended or archived by itself. "Typed in" is noted from outside the
    // page's reach (see "Unsent input" in BaseChromium.mm) and is never taken back while the same
    // document shows: Base can't tell a sent message from a draft, and guessing "sent" wrongly
    // loses work, while guessing "not sent" only keeps a page in memory.

    /// The user typed in the page, pasted into it, changed one of its form controls or dropped
    /// something on it.
    func noteInput() {
        guard page != nil else { return }
        hasUnsentInput = true
        pageHasTakenInput = true
    }

    /// The page shows another document. A new one starts with nothing typed. One reached with
    /// Back or Forward comes back with its form filled in as it was left (Chromium keeps that), so
    /// if anything was typed in this page before, it may be on screen again.
    func documentArrived(fromHistory: Bool) {
        hasUnsentInput = fromHistory && pageHasTakenInput
    }

    private func forgetInput() {
        hasUnsentInput = false
        pageHasTakenInput = false
    }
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
