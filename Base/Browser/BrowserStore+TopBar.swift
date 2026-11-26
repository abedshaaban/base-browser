import AppKit
import WebKit

/// Helpers used by the top bar layout and the Settings screens.
extension BrowserStore {
    // MARK: Tabs

    @discardableResult
    func duplicate(_ tab: Tab) -> Tab? {
        guard let space = space(containing: tab) else { return nil }
        return openTab(url: tab.url, in: space, after: tab)
    }

    func copyLink(of tab: Tab) {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// Closes the other tabs in the tab's space. Pinned tabs are kept, as in other browsers.
    func closeOtherTabs(keeping tab: Tab) {
        guard let space = space(containing: tab) else { return }
        close(space.tabs.filter { $0.id != tab.id }, keeping: tab, in: space)
    }

    /// Closes the tabs listed after `tab`: below it in the sidebar, to its right in the tab strip.
    func closeTabs(after tab: Tab) {
        guard let space = space(containing: tab), let index = space.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        close(Array(space.tabs[(index + 1)...]), keeping: tab, in: space)
    }

    /// Whether `closeTabs(after:)` would close anything.
    func hasTabs(after tab: Tab) -> Bool {
        guard let tabs = space(containing: tab)?.tabs, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        return index < tabs.count - 1
    }

    func hasOtherTabs(than tab: Tab) -> Bool {
        space(containing: tab)?.tabs.contains { $0.id != tab.id } ?? false
    }

    private func close(_ tabs: [Tab], keeping tab: Tab, in space: Space) {
        let selectionCloses = tabs.contains { $0.id == space.selectedTabID }
        for other in tabs { close(other) }
        guard selectionCloses else { return }
        // The tab that was right-clicked is the one the user is looking at afterwards.
        if space.id == activeSpace.id { select(tab) } else { space.selectedTabID = tab.id }
    }

    // MARK: Spaces

    func spaces(using profileID: UUID) -> [Space] {
        spaces.filter { $0.profileID == profileID }
    }

    /// Switches a space to another profile. Web views can't change data stores,
    /// so existing tabs are recreated (same ids and history) in the new profile.
    func setProfile(_ profileID: UUID, for space: Space) {
        guard space.profileID != profileID, profile(id: profileID) != nil else { return }
        space.profileID = profileID
        space.pinnedTabs = space.pinnedTabs.map { rebuilt($0, in: profileID) }
        space.tabs = space.tabs.map { rebuilt($0, in: profileID) }
        scheduleSave()
    }

    /// Closes a tab's page and returns a new tab in its place (same id, address and history), which
    /// starts over in `profileID` when it is next shown.
    private func rebuilt(_ tab: Tab, in profileID: UUID) -> Tab {
        let record = tab.record
        emit(.closed(tab))
        tab.suspend()
        let fresh = Tab(
            id: record.id, profileID: profileID, url: record.url, title: record.title,
            lastActiveAt: record.lastActiveAt, interactionState: record.interactionState, history: record.history
        )
        fresh.favicon = tab.favicon
        fresh.owner = self
        emit(.opened(fresh))
        return fresh
    }

    /// Closes every page a profile has open. The tabs stay, and load again when they are next shown.
    private func restartPages(using profileID: UUID) {
        for space in spaces(using: profileID) {
            space.pinnedTabs = space.pinnedTabs.map { $0.isSuspended ? $0 : rebuilt($0, in: profileID) }
            space.tabs = space.tabs.map { $0.isSuspended ? $0 : rebuilt($0, in: profileID) }
        }
    }

    // MARK: Profiles

    func renameProfile(_ profileID: UUID, to name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].name = name
        scheduleSave()
    }

    func canRemoveProfile(_ profileID: UUID) -> Bool {
        profiles.count > 1 && spaces(using: profileID).isEmpty
    }

    /// Deletes an unused profile and its persistent website data, for both engines: once the
    /// profile is off the list, nothing could clear what the other engine kept for it.
    func removeProfile(_ profileID: UUID) {
        guard canRemoveProfile(profileID) else { return }
        let chromiumPath = chromiumProfilePath(for: profileID)
        profiles.removeAll { $0.id == profileID }
        scheduleSave()
        Task {
            if let chromiumPath {
                // Without Chromium running here (WebKit), another copy of Base may have the folder open:
                // it is then deleted when Chromium next starts in this one.
                await withCheckedContinuation { done in
                    ChromiumRuntime.deleteProfile(atPath: chromiumPath) { done.resume() }
                }
            }
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: profileID)
            } catch where PageEngine.current == .webKit {
                // Store still referenced in this session; wipe its contents instead.
                await dataStore(for: profileID).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            } catch {
                // WebKit never kept anything for this profile.
            }
        }
    }

    /// Removes cookies, logins, storage and caches for one profile. False when a part of it couldn't
    /// be cleared.
    @discardableResult
    func clearWebsiteData(for profileID: UUID) async -> Bool {
        let complete: Bool
        switch PageEngine.current {
        case .chromium:
            let path = chromiumProfilePath(for: profileID)
            complete = await withCheckedContinuation { done in
                // From this call on, the profile's new pages start in a new, empty context.
                ChromiumRuntime.clearData(forProfilePath: path) { done.resume(returning: $0) }
                // Pages left open would keep the old context, and the sign-ins in it. They close, and
                // start over in the new one when they are next shown.
                restartPages(using: profileID)
            }
        case .webKit:
            await dataStore(for: profileID).removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
            )
            complete = true
        }
        await removeOtherEngineData(for: profileID)
        return complete
    }

    /// The engine that isn't running may hold data for the profile from earlier runs. Nothing in
    /// this run shows it, and it would be back the day the engine is switched.
    private func removeOtherEngineData(for profileID: UUID) async {
        switch PageEngine.current {
        case .chromium:
            // Scratch and private profiles never had a WebKit store on disk.
            guard !isPrivate, !AppPaths.isIsolated else { return }
            try? await WKWebsiteDataStore.remove(forIdentifier: profileID)
        case .webKit:
            // Chromium isn't running here; another copy of Base may have the folder open. It goes
            // when Chromium next starts in this one, before the profile is opened.
            guard let path = chromiumProfilePath(for: profileID) else { return }
            _ = await withCheckedContinuation { done in
                ChromiumRuntime.clearData(forProfilePath: path) { done.resume(returning: $0) }
            }
        }
    }

    @discardableResult
    func clearAllWebsiteData() async -> Bool {
        var complete = true
        for profile in profiles {
            let cleared = await clearWebsiteData(for: profile.id)
            if !cleared { complete = false }
        }
        return complete
    }

    /// Removes cached copies of files for every profile; sign-ins and site storage stay.
    @discardableResult
    func clearCaches() async -> Bool {
        var complete = true
        switch PageEngine.current {
        case .chromium:
            for profile in profiles {
                let path = chromiumProfilePath(for: profile.id)
                let cleared = await withCheckedContinuation { done in
                    ChromiumRuntime.clearCache(forProfilePath: path) { done.resume(returning: $0) }
                }
                if !cleared { complete = false }
            }
        case .webKit:
            let types: Set<String> = [
                WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache,
            ]
            for profile in profiles {
                await dataStore(for: profile.id).removeData(ofTypes: types, modifiedSince: .distantPast)
            }
        }
        return complete
    }

    func clearRecentlyClosed() {
        recentlyClosed = []
        scheduleSave()
    }
}
