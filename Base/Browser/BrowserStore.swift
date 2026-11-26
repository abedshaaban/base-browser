import AppKit
import Observation
import SwiftUI
import WebKit

/// Single source of truth for the browser: profiles, spaces, tabs, selection, and persistence.
/// Both layouts (sidebar / top bar) are just views over this store.
@Observable
final class BrowserStore {
    var profiles: [Profile]
    var spaces: [Space]
    var activeSpaceID: UUID
    var recentlyClosed: [TabRecord]

    var layoutMode: LayoutMode {
        didSet { UserDefaults.standard.set(layoutMode.rawValue, forKey: DefaultsKey.layoutMode) }
    }
    var isSidebarVisible = true

    /// Command bar (⌘T / ⌘L) presentation, owned by the CommandBar feature.
    var commandBar = CommandBarState()

    /// Find-on-page bar (⌘F), owned by the Find feature.
    var findBar = FindBarState()
    /// True while a page (a video, usually) has the whole window to itself.
    var isPageFullscreen = false
    @ObservationIgnored var pageEnteredWindowFullscreen = false
    /// The Chromium page that has the screen while `isPageFullscreen` is set.
    @ObservationIgnored weak var fullscreenPage: ChromiumPage?
    @ObservationIgnored var fullscreenExitObserver: (any NSObjectProtocol)?

    /// Create / edit space pop-up presentation.
    var spaceEditor: SpaceEditorRequest?

    /// The first-run setup assistant (also under Base → Set Up Base…).
    var isSetupPresented = false

    /// Saved pages. Every window of the app shares one set; tests get their own next to their state file.
    @ObservationIgnored let bookmarks: BookmarkStore

    /// Hooks other features (e.g. extensions) use to customize every new web view configuration.
    @ObservationIgnored var configurationHooks: [(WKWebViewConfiguration, Profile) -> Void] = []

    /// Observers notified of tab lifecycle changes (used e.g. by the extension host).
    @ObservationIgnored var tabEventObservers: [(TabEvent) -> Void] = []

    @ObservationIgnored private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    // Used by the persistence and maintenance extensions.
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var saveDeadline: ContinuousClock.Instant?
    @ObservationIgnored var maintenanceTimer: Timer?
    @ObservationIgnored var memoryPressure: (any DispatchSourceMemoryPressure)?
    @ObservationIgnored let sessionWriter: SessionWriter
    /// Idle time is counted from here at the earliest: tabs don't age while the app is quit.
    @ObservationIgnored var launchedAt = Date.now

    /// A private store keeps nothing: no saved session, no history, and cookies live in memory
    /// until the private window closes.
    let isPrivate: Bool

    init(stateURL: URL = BrowserStore.defaultStateURL, isPrivate: Bool = false) {
        sessionWriter = SessionWriter(url: stateURL)
        self.isPrivate = isPrivate
        bookmarks = stateURL == BrowserStore.defaultStateURL
            ? .shared
            : BookmarkStore(fileURL: stateURL.deletingLastPathComponent().appending(path: "bookmarks.json"))
        self.layoutMode = UserDefaults.standard.string(forKey: DefaultsKey.layoutMode)
            .flatMap(LayoutMode.init(rawValue:)) ?? .sidebar

        if isPrivate {
            let (profile, space) = BrowserStore.makePrivateSession()
            profiles = [profile]
            spaces = [space]
            activeSpaceID = space.id
            recentlyClosed = []
        } else if let state = BrowserStore.loadState(from: stateURL) {
            profiles = state.profiles
            spaces = state.spaces.map(BrowserStore.makeSpace)
            activeSpaceID = state.activeSpaceID ?? state.spaces[0].id
            recentlyClosed = state.recentlyClosed
        } else {
            let profile = Profile(id: UUID(), name: "Personal")
            let space = Space(name: "Personal", icon: "person.fill", colorHex: SpacePalette.colors[0], profileID: profile.id)
            profiles = [profile]
            spaces = [space]
            activeSpaceID = space.id
            recentlyClosed = []
        }

        if !spaces.contains(where: { $0.id == activeSpaceID }) { activeSpaceID = spaces[0].id }
        for tab in spaces.flatMap(\.allTabs) { tab.owner = self }
        startMaintenance()
        if PageEngine.current == .chromium { observeWindowFullscreenExit() }
    }

    // MARK: Derived state

    var activeSpace: Space { spaces.first { $0.id == activeSpaceID } ?? spaces[0] }
    var selectedTab: Tab? { activeSpace.selectedTab }

    func profile(id: UUID) -> Profile? { profiles.first { $0.id == id } }
    func space(containing tab: Tab) -> Space? { spaces.first { $0.contains(tab) } }

    // MARK: Profiles & web view configuration

    /// Each profile gets an isolated, persistent cookie/storage jar.
    func dataStore(for profileID: UUID) -> WKWebsiteDataStore {
        if let store = dataStores[profileID] { return store }
        let store = AppPaths.isIsolated || isPrivate ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore(forIdentifier: profileID)
        dataStores[profileID] = store
        return store
    }

    func makeConfiguration(for profileID: UUID) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore(for: profileID)
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // Pop-ups need a click; a page can't open windows by itself.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        ContextMenuBridge.install(in: configuration)
        LinkHoverBridge.install(in: configuration)
        PageCompatibility.install(in: configuration)
        WebInspector.enableDeveloperExtras(in: configuration)
        if let profile = profile(id: profileID) {
            for hook in configurationHooks { hook(configuration, profile) }
        }
        return configuration
    }

    /// Live web view for a tab (wakes it up if suspended).
    func webView(for tab: Tab) -> WKWebView {
        tab.ensureWebView { makeConfiguration(for: tab.profileID) }
    }

    @discardableResult
    func addProfile(name: String) -> Profile {
        let profile = Profile(id: UUID(), name: name)
        profiles.append(profile)
        scheduleSave()
        return profile
    }

    // MARK: Spaces

    @discardableResult
    func addSpace(name: String, icon: String = "circle.fill", colorHex: String? = nil, profileID: UUID? = nil) -> Space {
        let space = Space(
            name: name,
            icon: icon,
            colorHex: colorHex ?? SpacePalette.colors[spaces.count % SpacePalette.colors.count],
            profileID: profileID ?? activeSpace.profileID
        )
        spaces.append(space)
        activeSpaceID = space.id
        scheduleSave()
        return space
    }

    func deleteSpace(_ space: Space) {
        guard spaces.count > 1 else { return }
        // Closed like any other tabs: they can be reopened, and observers (extensions) hear about it.
        space.allTabs.reversed().forEach { close($0) }
        spaces.removeAll { $0.id == space.id }
        if activeSpaceID == space.id { activeSpaceID = spaces[0].id }
        scheduleSave()
    }

    func selectSpace(_ space: Space) {
        activeSpaceID = space.id
        space.selectedTab?.lastActiveAt = .now
        endPageFullscreenIfHidden()
        scheduleSave()
    }

    func selectSpace(at index: Int) {
        guard spaces.indices.contains(index) else { return }
        selectSpace(spaces[index])
    }

    func selectAdjacentSpace(offset: Int) {
        guard let index = spaces.firstIndex(where: { $0.id == activeSpaceID }) else { return }
        selectSpace(at: (index + offset + spaces.count) % spaces.count)
    }

    func moveSpaces(from source: IndexSet, to destination: Int) {
        spaces.move(fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    // MARK: Tabs

    @discardableResult
    func openTab(url: URL?, in space: Space? = nil, select: Bool = true, after anchor: Tab? = nil) -> Tab {
        let space = space ?? activeSpace
        let tab = Tab(profileID: space.profileID, url: url)
        tab.owner = self
        insert(tab, into: space, after: anchor)
        emit(.opened(tab))
        if select {
            self.select(tab)
        } else if url != nil {
            wake(tab) // background tabs start loading right away
        }
        scheduleSave()
        return tab
    }

    /// Opens whatever the user typed (URL or search) in a new tab.
    @discardableResult
    func open(input: String, in space: Space? = nil) -> Tab? {
        guard let url = URLInput.url(from: input) else { return nil }
        return openTab(url: url, in: space)
    }

    /// Navigates the selected tab, or opens a new one if there is none.
    func navigate(input: String) {
        guard let url = URLInput.url(from: input) else { return }
        if let tab = selectedTab {
            wake(tab)
            tab.load(url)
        } else {
            openTab(url: url)
        }
    }

    /// Wraps a web view WebKit created for `window.open` / target=_blank.
    func adoptTab(webView: WKWebView, url: URL? = nil, after anchor: Tab) {
        let space = space(containing: anchor) ?? activeSpace
        let tab = Tab(profileID: space.profileID, url: url)
        tab.owner = self
        tab.attach(webView)
        insert(tab, into: space, after: anchor)
        emit(.opened(tab))
        select(tab)
        scheduleSave()
    }

    func select(_ tab: Tab) {
        guard let space = space(containing: tab) else { return }
        let previous = selectedTab
        activeSpaceID = space.id
        space.selectedTabID = tab.id
        tab.lastActiveAt = .now
        if previous?.id != tab.id { emit(.activated(tab, previous: previous)) }
        endPageFullscreenIfHidden()
        scheduleSave()
    }

    /// `remember: false` skips the reopen list, for tabs that never showed a page.
    func close(_ tab: Tab, remember: Bool = true) {
        guard let space = space(containing: tab) else { return }
        if remember { rememberClosed(tab.record) }

        let ordered = space.allTabs
        let index = ordered.firstIndex { $0.id == tab.id } ?? 0
        space.pinnedTabs.removeAll { $0.id == tab.id }
        space.tabs.removeAll { $0.id == tab.id }
        emit(.closed(tab))
        tab.suspend()

        if space.selectedTabID == tab.id {
            let remaining = space.allTabs
            space.selectedTabID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        }
        scheduleSave()
    }

    func closeSelectedTab() {
        if let tab = selectedTab { close(tab) }
    }

    /// Quitting with Chromium: the pages are about to close, and Chromium's back/forward list goes with
    /// each one. Every tab takes its own copy now (see `Tab`'s "Saved history") for the session file.
    func keepPageHistoriesForQuit() {
        for tab in spaces.flatMap(\.allTabs) { tab.keepPageHistory() }
    }

    static let recentlyClosedLimit = 300
    /// Only the latest closed tabs keep their back/forward history; older ones reopen at their address.
    /// That keeps the list long (auto-archive can close many tabs at once) without bloating the session file.
    static let recentlyClosedWithHistory = 25

    private func rememberClosed(_ record: TabRecord) {
        guard record.url != nil else { return }
        recentlyClosed.insert(record, at: 0)
        if recentlyClosed.count > Self.recentlyClosedWithHistory {
            recentlyClosed[Self.recentlyClosedWithHistory].interactionState = nil
            recentlyClosed[Self.recentlyClosedWithHistory].history = nil
        }
        if recentlyClosed.count > Self.recentlyClosedLimit { recentlyClosed.removeLast(recentlyClosed.count - Self.recentlyClosedLimit) }
    }

    func reopenLastClosedTab() {
        if let record = recentlyClosed.first { reopen(record) }
    }

    func reopen(_ record: TabRecord) {
        guard let index = recentlyClosed.firstIndex(where: { $0.id == record.id }) else { return }
        recentlyClosed.remove(at: index)
        let tab = Tab(
            profileID: activeSpace.profileID, url: record.url, title: record.title,
            interactionState: record.interactionState, history: record.history
        )
        tab.owner = self
        activeSpace.tabs.insert(tab, at: 0)
        emit(.opened(tab))
        select(tab)
    }

    func togglePin(_ tab: Tab) {
        guard let space = space(containing: tab) else { return }
        if space.isPinned(tab) {
            space.pinnedTabs.removeAll { $0.id == tab.id }
            space.tabs.insert(tab, at: 0)
        } else {
            space.tabs.removeAll { $0.id == tab.id }
            space.pinnedTabs.append(tab)
        }
        scheduleSave()
    }

    func move(_ tab: Tab, to space: Space) {
        guard let from = self.space(containing: tab), from.id != space.id else { return }
        from.pinnedTabs.removeAll { $0.id == tab.id }
        from.tabs.removeAll { $0.id == tab.id }
        if from.selectedTabID == tab.id { from.selectedTabID = from.allTabs.first?.id }
        // Profiles differ per space; a web view can't change data stores, so the tab is recreated
        // in the new one with its back/forward history.
        let record = tab.record
        let moved = Tab(
            profileID: space.profileID, url: record.url, title: record.title,
            lastActiveAt: record.lastActiveAt, interactionState: record.interactionState, history: record.history
        )
        moved.favicon = tab.favicon
        moved.owner = self
        emit(.closed(tab))
        tab.suspend()
        space.tabs.insert(moved, at: 0)
        // A space with nothing selected would show an empty page area when switched to.
        if space.selectedTabID == nil { space.selectedTabID = moved.id }
        emit(.opened(moved))
        scheduleSave()
    }

    func moveTabs(in space: Space, pinned: Bool, from source: IndexSet, to destination: Int) {
        if pinned {
            space.pinnedTabs.move(fromOffsets: source, toOffset: destination)
        } else {
            space.tabs.move(fromOffsets: source, toOffset: destination)
        }
        scheduleSave()
    }

    func selectTab(at index: Int) {
        let tabs = activeSpace.allTabs
        guard !tabs.isEmpty else { return }
        select(index < 0 || index >= tabs.count ? tabs[tabs.count - 1] : tabs[index])
    }

    func selectAdjacentTab(offset: Int) {
        let tabs = activeSpace.allTabs
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == activeSpace.selectedTabID } ?? 0
        select(tabs[(current + offset + tabs.count) % tabs.count])
    }

    /// Called by tabs after each finished navigation.
    func didFinishNavigation(in tab: Tab) {
        if !isPrivate, let url = tab.url { HistoryStore.shared.record(url: url, title: tab.title, profileID: tab.profileID) }
        scheduleSave()
    }

    func emit(_ event: TabEvent) {
        for observer in tabEventObservers { observer(event) }
    }

    func insert(_ tab: Tab, into space: Space, after anchor: Tab?) {
        if let anchor, let index = space.tabs.firstIndex(where: { $0.id == anchor.id }) {
            space.tabs.insert(tab, at: index + 1)
        } else {
            space.tabs.insert(tab, at: 0)
        }
    }

    // MARK: Private browsing

    private static func makePrivateSession() -> (Profile, Space) {
        let profile = Profile(id: UUID(), name: "Private")
        return (profile, Space(name: "Private", icon: "eyeglasses", colorHex: "#4A4458", profileID: profile.id))
    }

    /// Called when the private window closes: drops every tab and the in-memory cookies and site data.
    func endPrivateSession() {
        guard isPrivate else { return }
        for tab in spaces.flatMap(\.allTabs) {
            emit(.closed(tab))
            tab.suspend()
        }
        let (profile, space) = BrowserStore.makePrivateSession()
        profiles = [profile]
        spaces = [space]
        activeSpaceID = space.id
        recentlyClosed = []
        dataStores = [:]
        findBar = FindBarState()
        DownloadManager.shared.forgetPrivateDownloads()
        ChromiumRuntime.forgetPrivateData()
    }
}

enum TabEvent {
    case opened(Tab)
    case closed(Tab)
    case activated(Tab, previous: Tab?)
}
