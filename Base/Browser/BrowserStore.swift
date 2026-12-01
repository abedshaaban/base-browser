import AppKit
import Observation
import SwiftUI

/// Single source of truth for the browser: profiles, spaces, tabs, selection, and persistence.
/// Both layouts (sidebar / top bar) are just views over this store.
@Observable
final class BrowserStore {
    var profiles: [Profile]
    var spaces: [Space]
    /// The favorites grid at the top of every space ("Pin to Top"). A favorite is in no space: it
    /// shows in whichever one it is selected in, and keeps the profile it was pinned in, so it stays
    /// signed in wherever it is opened from.
    var favorites: [Tab]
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
            favorites = []
            activeSpaceID = space.id
            recentlyClosed = []
        } else if let state = BrowserStore.loadState(from: stateURL).map(BrowserStore.gatheringFavorites) {
            let known = Set(state.profiles.map(\.id))
            profiles = state.profiles
            spaces = state.spaces.map { BrowserStore.makeSpace(from: $0, profiles: known) }
            // A favorite whose profile has gone (a damaged file) loads in the first space's.
            favorites = (state.favorites ?? []).map { BrowserStore.makeTab(from: $0, profileID: state.spaces[0].profileID, profiles: known) }
            activeSpaceID = state.activeSpaceID ?? state.spaces[0].id
            recentlyClosed = state.recentlyClosed
        } else {
            let profile = Profile(id: UUID(), name: "Personal")
            let space = Space(name: "Personal", icon: "person.fill", colorHex: SpacePalette.colors[0], profileID: profile.id)
            profiles = [profile]
            spaces = [space]
            favorites = []
            activeSpaceID = space.id
            recentlyClosed = []
        }

        if !spaces.contains(where: { $0.id == activeSpaceID }) { activeSpaceID = spaces[0].id }
        for tab in allTabs { tab.owner = self }
        startMaintenance()
        observeWindowFullscreenExit()
    }

    // MARK: Derived state

    var activeSpace: Space { spaces.first { $0.id == activeSpaceID } ?? spaces[0] }
    var selectedTab: Tab? { selectedTab(in: activeSpace) }

    /// The tab a space shows: one of its own, or a favorite.
    func selectedTab(in space: Space) -> Tab? {
        guard let id = space.selectedTabID else { return nil }
        return favorites.first { $0.id == id } ?? space.tab(id: id)
    }

    func profile(id: UUID) -> Profile? { profiles.first { $0.id == id } }

    func isFavorite(_ tab: Tab) -> Bool { favorites.contains { $0.id == tab.id } }

    /// The space a tab is in. Nil for a favorite, which is in none (see `space(showing:)`).
    func space(containing tab: Tab) -> Space? { spaces.first { $0.contains(tab) } }

    /// The space a tab is in or, for a favorite, the one it is showing in: the active space. For
    /// acting on a tab where the user sees it (opening a tab next to it, closing the others).
    func space(showing tab: Tab) -> Space? { isFavorite(tab) ? activeSpace : space(containing: tab) }

    /// Where a tab sits in the sidebar: the favorites, or one of the two places in its space.
    func section(of tab: Tab) -> TabSection? { isFavorite(tab) ? .top : space(containing: tab)?.section(of: tab) }

    /// Every tab a space lists, in sidebar order: the favorites, then its own. ⌘1–9 count these.
    func tabs(in space: Space) -> [Tab] { favorites + space.allTabs }

    /// Every tab in the window: the favorites and each space's own.
    var allTabs: [Tab] { favorites + spaces.flatMap(\.allTabs) }

    // MARK: Profiles

    @discardableResult
    func addProfile(name: String) -> Profile {
        let profile = Profile(id: UUID(), name: name)
        profiles.append(profile)
        scheduleSave()
        return profile
    }

    // MARK: Spaces

    @discardableResult
    func addSpace(
        name: String, icon: String = "circle.fill", colorHex: String? = nil,
        tintIntensity: Double = SpaceTint.standard, appearance: SpaceAppearance = .auto, grain: Double = 0,
        profileID: UUID? = nil
    ) -> Space {
        let space = Space(
            name: name,
            icon: icon,
            colorHex: colorHex ?? SpacePalette.colors[spaces.count % SpacePalette.colors.count],
            tintIntensity: tintIntensity,
            appearance: appearance,
            grain: grain,
            profileID: profileID ?? activeSpace.profileID
        )
        spaces.append(space)
        activeSpaceID = space.id
        scheduleSave()
        return space
    }

    func deleteSpace(_ space: Space) {
        guard spaces.count > 1 else { return }
        // Closed like any other tabs, so they can be reopened. The favorites aren't the space's, and stay.
        space.allTabs.reversed().forEach { close($0) }
        spaces.removeAll { $0.id == space.id }
        if activeSpaceID == space.id { selectSpace(spaces[0]) }
        scheduleSave()
    }

    func selectSpace(_ space: Space) {
        activeSpaceID = space.id
        selectedTab(in: space)?.lastActiveAt = .now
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

    /// A tab opened from another (`anchor`: a link in it, Duplicate) loads in that tab's profile, the
    /// way Chromium opens a page a link asks for: a link in a favorite stays signed in.
    @discardableResult
    func openTab(url: URL?, in space: Space? = nil, select: Bool = true, after anchor: Tab? = nil) -> Tab {
        let space = space ?? activeSpace
        let tab = Tab(profileID: anchor?.profileID ?? space.profileID, url: url)
        tab.owner = self
        insert(tab, into: space, after: anchor)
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

    /// Shows a tab, switching to its space. A favorite shows in the space the user is in.
    func select(_ tab: Tab) {
        guard let space = space(showing: tab) else { return }
        activeSpaceID = space.id
        space.selectedTabID = tab.id
        tab.lastActiveAt = .now
        endPageFullscreenIfHidden()
        scheduleSave()
    }

    /// `remember: false` skips the reopen list, for tabs that never showed a page.
    func close(_ tab: Tab, remember: Bool = true) {
        guard isFavorite(tab) || space(containing: tab) != nil else { return }
        // With its profile, whatever space it was in, so it reopens signed in as it was.
        if remember { rememberClosed(tab.record(in: nil)) }

        // A favorite can be showing in every space; any other tab only in its own. Each moves on
        // to the tab that took its place in the list, unless that is a favorite or pinned tab with
        // no page (put away with its ×, say): closing one tab shouldn't load another the user let
        // go. Closing the last regular tab lands on the pinned tab above it, so this does happen.
        let showing = spaces.filter { $0.selectedTabID == tab.id }
        let indices = showing.map { space in tabs(in: space).firstIndex { $0.id == tab.id } ?? 0 }
        detach(tab)
        tab.suspend()

        for (space, index) in zip(showing, indices) {
            let remaining = tabs(in: space)
            let neighbour = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
            if let neighbour, !neighbour.isSuspended || space.tabs.contains(where: { $0.id == neighbour.id }) {
                space.selectedTabID = neighbour.id
            } else {
                space.selectedTabID = nextTab(in: space, leaving: [])?.id
            }
        }
        scheduleSave()
    }

    /// Takes a tab out of the favorites or out of its space. False when it is in neither.
    @discardableResult
    func detach(_ tab: Tab) -> Bool {
        if let index = favorites.firstIndex(where: { $0.id == tab.id }) {
            favorites.remove(at: index)
            return true
        }
        return space(containing: tab)?.detach(tab) ?? false
    }

    /// ⌘W. A tab pinned to its space stays, with its page put away (see `dismiss`).
    func closeSelectedTab() {
        if let tab = selectedTab { dismiss(tab) }
    }

    /// Quitting: the pages are about to close, and Chromium's back/forward list goes with
    /// each one. Every tab takes its own copy now (see `Tab`'s "Saved history") for the session file.
    func keepPageHistoriesForQuit() {
        for tab in allTabs { tab.keepPageHistory() }
    }

    static let recentlyClosedLimit = 300
    /// Only the latest closed tabs keep their back/forward history; older ones reopen at their address.
    /// That keeps the list long (auto-archive can close many tabs at once) without bloating the session file.
    static let recentlyClosedWithHistory = 25

    private func rememberClosed(_ record: TabRecord) {
        guard record.url != nil else { return }
        recentlyClosed.insert(record, at: 0)
        if recentlyClosed.count > Self.recentlyClosedWithHistory {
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
        // Back in a space with its own profile, so it keeps its sign-ins: this one if it has it,
        // otherwise the first that does. A profile since removed: the space showing.
        let profileID = record.profileID.flatMap { id in profiles.contains { $0.id == id } ? id : nil }
        let space = profileID.flatMap { id in activeSpace.profileID == id ? activeSpace : spaces.first { $0.profileID == id } } ?? activeSpace
        let tab = Tab(profileID: space.profileID, url: record.url, title: record.title, history: record.history)
        tab.owner = self
        space.tabs.insert(tab, at: 0)
        if space !== activeSpace { selectSpace(space) }
        select(tab)
    }

    /// Pin / Unpin Tab (the menu, its shortcut and the command bar): a pinned tab, wherever it is
    /// pinned, goes back to the regular tabs; any other is pinned to its space, as ⌘D does in Arc.
    /// The favorites are a step further, through "Pin to Top".
    func togglePin(_ tab: Tab) {
        guard let section = section(of: tab) else { return }
        if section == .unpinned { pinToSpace(tab) } else { unpin(tab) }
    }

    /// "Move to Space". Not for a favorite, which every space has already.
    func move(_ tab: Tab, to space: Space) {
        guard let from = self.space(containing: tab), from.id != space.id else { return }
        let wasPinnedToSpace = from.isPinnedToSpace(tab)
        from.detach(tab)
        if from.selectedTabID == tab.id { from.selectedTabID = tabs(in: from).first?.id }
        // Profiles differ per space; a page can't change profiles, so the tab is recreated in the
        // new one with its back/forward history.
        let moved = Tab(record: tab.record, profileID: space.profileID)
        moved.favicon = tab.favicon
        moved.owner = self
        tab.suspend()
        // A tab pinned to its space stays pinned in the new one, with its pinned page. Its folder
        // stays behind: the other space has folders of its own.
        if wasPinnedToSpace {
            space.pinnedItems.append(.tab(moved))
        } else {
            moved.pinnedPage = nil
            space.tabs.insert(moved, at: 0)
        }
        // A space with nothing selected would show an empty page area when switched to.
        if space.selectedTabID == nil { space.selectedTabID = moved.id }
        scheduleSave()
    }

    /// Reorders the favorites (`space` nil) or a space's regular tabs.
    func moveTabs(in space: Space?, from source: IndexSet, to destination: Int) {
        if let space {
            space.tabs.move(fromOffsets: source, toOffset: destination)
        } else {
            favorites.move(fromOffsets: source, toOffset: destination)
        }
        scheduleSave()
    }

    func selectTab(at index: Int) {
        let tabs = tabs(in: activeSpace)
        guard !tabs.isEmpty else { return }
        select(index < 0 || index >= tabs.count ? tabs[tabs.count - 1] : tabs[index])
    }

    func selectAdjacentTab(offset: Int) {
        let tabs = tabs(in: activeSpace)
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == activeSpace.selectedTabID } ?? 0
        select(tabs[(current + offset + tabs.count) % tabs.count])
    }

    /// Called by tabs after each finished navigation.
    func didFinishNavigation(in tab: Tab) {
        if !isPrivate, let url = tab.url { HistoryStore.shared.record(url: url, title: tab.title, profileID: tab.profileID) }
        // A tab pinned while its page was still loading has the page's real title by now.
        if let pinned = tab.pinnedPage, pinned.matches(tab.url), !tab.title.isEmpty { tab.pinnedPage?.title = tab.title }
        scheduleSave()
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
        for tab in allTabs {
                tab.suspend()
        }
        let (profile, space) = BrowserStore.makePrivateSession()
        profiles = [profile]
        spaces = [space]
        favorites = []
        activeSpaceID = space.id
        recentlyClosed = []
        findBar = FindBarState()
        DownloadManager.shared.forgetPrivateDownloads()
        ChromiumRuntime.forgetPrivateData()
    }
}
