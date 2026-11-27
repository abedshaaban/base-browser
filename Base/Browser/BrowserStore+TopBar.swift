import AppKit

/// Helpers used by the top bar layout and the Settings screens.
extension BrowserStore {
    // MARK: Tabs

    @discardableResult
    func duplicate(_ tab: Tab) -> Tab? {
        guard let space = space(showing: tab) else { return nil }
        return openTab(url: tab.url, in: space, after: tab)
    }

    func copyLink(of tab: Tab) {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// Closes the other tabs in the tab's space (for a favorite, the space showing). Pinned tabs are
    /// kept, as in other browsers.
    func closeOtherTabs(keeping tab: Tab) {
        guard let space = space(showing: tab) else { return }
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
        space(showing: tab)?.tabs.contains { $0.id != tab.id } ?? false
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

    /// Switches a space to another profile. Pages can't change profiles, so existing tabs are
    /// recreated (same ids and history) in the new profile.
    func setProfile(_ profileID: UUID, for space: Space) {
        guard space.profileID != profileID, profile(id: profileID) != nil else { return }
        space.profileID = profileID
        space.replaceTabs { rebuilt($0, in: profileID) }
        scheduleSave()
    }

    /// Closes a tab's page and returns a new tab in its place (same id, address, history and pinned page), which
    /// starts over in `profileID` when it is next shown.
    private func rebuilt(_ tab: Tab, in profileID: UUID) -> Tab {
        let record = tab.record
        tab.suspend()
        let fresh = Tab(record: record, profileID: profileID)
        fresh.favicon = tab.favicon
        fresh.owner = self
        return fresh
    }

    /// Closes every page a profile has open, wherever its tab is: a favorite, or a tab opened from
    /// one, can be in another profile than the spaces around it. The tabs stay, and load again when
    /// they are next shown.
    private func restartPages(using profileID: UUID) {
        func restarted(_ tab: Tab) -> Tab { tab.profileID == profileID && !tab.isSuspended ? rebuilt(tab, in: profileID) : tab }
        favorites = favorites.map(restarted)
        for space in spaces { space.replaceTabs(restarted) }
    }

    // MARK: Profiles

    func renameProfile(_ profileID: UUID, to name: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].name = name
        scheduleSave()
    }

    /// Whether any favorite loads in the profile.
    func favoritesUse(_ profileID: UUID) -> Bool {
        favorites.contains { $0.profileID == profileID }
    }

    /// A profile can go once nothing uses it: no space, and no tab kept in it (a favorite, or a tab
    /// opened from one).
    func canRemoveProfile(_ profileID: UUID) -> Bool {
        profiles.count > 1 && spaces(using: profileID).isEmpty && !allTabs.contains { $0.profileID == profileID }
    }

    /// Deletes an unused profile and its persistent website data.
    func removeProfile(_ profileID: UUID) {
        guard canRemoveProfile(profileID) else { return }
        let chromiumPath = chromiumProfilePath(for: profileID)
        profiles.removeAll { $0.id == profileID }
        scheduleSave()
        // Its history too: nothing could show it any more, but it would stay on disk.
        HistoryStore.shared.clear(profileID: profileID)
        // Its folders go right away, or once Chromium has stopped if a page had them open.
        if let chromiumPath { ChromiumRuntime.deleteProfile(atPath: chromiumPath) {} }
    }

    /// Removes cookies, logins, storage and caches for one profile. False when a part of it couldn't
    /// be cleared.
    @discardableResult
    func clearWebsiteData(for profileID: UUID) async -> Bool {
        let path = chromiumProfilePath(for: profileID)
        return await withCheckedContinuation { done in
            // From this call on, the profile's new pages start in a new, empty context.
            ChromiumRuntime.clearData(forProfilePath: path) { done.resume(returning: $0) }
            // Pages left open would keep the old context, and the sign-ins in it. They close, and
            // start over in the new one when they are next shown.
            restartPages(using: profileID)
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
        for profile in profiles {
            let path = chromiumProfilePath(for: profile.id)
            let cleared = await withCheckedContinuation { done in
                ChromiumRuntime.clearCache(forProfilePath: path) { done.resume(returning: $0) }
            }
            if !cleared { complete = false }
        }
        return complete
    }

    func clearRecentlyClosed() {
        recentlyClosed = []
        scheduleSave()
    }
}
