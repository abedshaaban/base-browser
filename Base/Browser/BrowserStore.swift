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

    /// Create / edit space pop-up presentation.
    var spaceEditor: SpaceEditorRequest?

    /// Hooks other features (e.g. extensions) use to customize every new web view configuration.
    @ObservationIgnored var configurationHooks: [(WKWebViewConfiguration, Profile) -> Void] = []

    /// Observers notified of tab lifecycle changes (used e.g. by the extension host).
    @ObservationIgnored var tabEventObservers: [(TabEvent) -> Void] = []

    @ObservationIgnored private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceTimer: Timer?
    @ObservationIgnored private let stateURL: URL

    init(stateURL: URL = BrowserStore.defaultStateURL) {
        self.stateURL = stateURL
        self.layoutMode = UserDefaults.standard.string(forKey: DefaultsKey.layoutMode)
            .flatMap(LayoutMode.init(rawValue:)) ?? .sidebar

        if let data = try? Data(contentsOf: stateURL),
           let state = try? JSONDecoder().decode(AppStateRecord.self, from: data),
           !state.spaces.isEmpty, !state.profiles.isEmpty {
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
        let store = WKWebsiteDataStore(forIdentifier: profileID)
        dataStores[profileID] = store
        return store
    }

    func makeConfiguration(for profileID: UUID) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore(for: profileID)
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        ContextMenuBridge.install(in: configuration)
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
        space.allTabs.forEach { $0.suspend() }
        spaces.removeAll { $0.id == space.id }
        if activeSpaceID == space.id { activeSpaceID = spaces[0].id }
        scheduleSave()
    }

    func selectSpace(_ space: Space) {
        activeSpaceID = space.id
        space.selectedTab?.lastActiveAt = .now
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
            _ = webView(for: tab) // background tabs start loading right away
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
            _ = webView(for: tab)
            tab.load(url)
        } else {
            openTab(url: url)
        }
    }

    /// Wraps a web view WebKit created for `window.open` / target=_blank.
    func adoptTab(webView: WKWebView, url: URL?, after anchor: Tab) {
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
        scheduleSave()
    }

    func close(_ tab: Tab) {
        guard let space = space(containing: tab) else { return }
        recentlyClosed.insert(tab.record, at: 0)
        recentlyClosed = Array(recentlyClosed.prefix(50))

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

    func reopenLastClosedTab() {
        guard !recentlyClosed.isEmpty else { return }
        let record = recentlyClosed.removeFirst()
        let tab = Tab(profileID: activeSpace.profileID, url: record.url, title: record.title, interactionState: record.interactionState)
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
        // Profiles differ per space; a web view can't change data stores, so reload in the new one.
        let moved = Tab(profileID: space.profileID, url: tab.url, title: tab.title)
        moved.owner = self
        emit(.closed(tab))
        tab.suspend()
        space.tabs.insert(moved, at: 0)
        emit(.opened(moved))
        scheduleSave()
    }

    func moveTabs(in space: Space, pinned: Bool, from source: IndexSet, to destination: Int) {
        if pinned { space.pinnedTabs.move(fromOffsets: source, toOffset: destination) }
        else { space.tabs.move(fromOffsets: source, toOffset: destination) }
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
        if let url = tab.url { HistoryStore.shared.record(url: url, title: tab.title, profileID: tab.profileID) }
        scheduleSave()
    }

    func emit(_ event: TabEvent) {
        for observer in tabEventObservers { observer(event) }
    }

    private func insert(_ tab: Tab, into space: Space, after anchor: Tab?) {
        if let anchor, let index = space.tabs.firstIndex(where: { $0.id == anchor.id }) {
            space.tabs.insert(tab, at: index + 1)
        } else {
            space.tabs.insert(tab, at: 0)
        }
    }

    // MARK: Memory: suspension & auto-archive

    private func startMaintenance() {
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runMaintenance() }
        }
    }

    func runMaintenance(now: Date = .now) {
        let defaults = UserDefaults.standard
        let suspendMinutes = defaults.object(forKey: DefaultsKey.suspendAfterMinutes) as? Int ?? 0
        let archiveHours = defaults.object(forKey: DefaultsKey.archiveAfterHours) as? Int ?? 12
        let visibleID = selectedTab?.id

        for space in spaces {
            for tab in space.allTabs where tab.id != visibleID && !tab.isSuspended {
                guard suspendMinutes > 0, now.timeIntervalSince(tab.lastActiveAt) > Double(suspendMinutes) * 60 else { continue }
                if tab.webView?.cameraCaptureState == .active || tab.webView?.microphoneCaptureState == .active { continue }
                tab.suspend()
            }
            if archiveHours > 0 {
                let stale = space.tabs.filter {
                    $0.id != space.selectedTabID && now.timeIntervalSince($0.lastActiveAt) > Double(archiveHours) * 3600
                }
                stale.forEach(close)
            }
        }
    }

    // MARK: Persistence

    static var defaultStateURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "Base", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "state.json")
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        let state = AppStateRecord(
            profiles: profiles,
            spaces: spaces.map(\.record),
            activeSpaceID: activeSpaceID,
            recentlyClosed: recentlyClosed
        )
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            NSLog("Base: failed to save state: \(error)")
        }
    }

    private static func makeSpace(from record: SpaceRecord) -> Space {
        func tab(_ r: TabRecord) -> Tab {
            Tab(id: r.id, profileID: record.profileID, url: r.url, title: r.title, lastActiveAt: r.lastActiveAt, interactionState: r.interactionState)
        }
        return Space(
            id: record.id, name: record.name, icon: record.icon, colorHex: record.colorHex, profileID: record.profileID,
            pinnedTabs: record.pinned.map(tab), tabs: record.tabs.map(tab), selectedTabID: record.selectedTabID
        )
    }
}

enum TabEvent {
    case opened(Tab)
    case closed(Tab)
    case activated(Tab, previous: Tab?)
}
