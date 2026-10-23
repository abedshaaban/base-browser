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

    // MARK: Spaces

    func spaces(using profileID: UUID) -> [Space] {
        spaces.filter { $0.profileID == profileID }
    }

    /// Switches a space to another profile. Web views can't change data stores,
    /// so existing tabs are recreated (same ids and history) in the new profile.
    func setProfile(_ profileID: UUID, for space: Space) {
        guard space.profileID != profileID, profile(id: profileID) != nil else { return }
        space.profileID = profileID
        func rebuild(_ tab: Tab) -> Tab {
            let record = tab.record
            emit(.closed(tab))
            tab.suspend()
            let fresh = Tab(
                id: record.id, profileID: profileID, url: record.url, title: record.title,
                lastActiveAt: record.lastActiveAt, interactionState: record.interactionState
            )
            fresh.favicon = tab.favicon
            fresh.owner = self
            emit(.opened(fresh))
            return fresh
        }
        space.pinnedTabs = space.pinnedTabs.map(rebuild)
        space.tabs = space.tabs.map(rebuild)
        scheduleSave()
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

    /// Deletes an unused profile and its persistent website data.
    func removeProfile(_ profileID: UUID) {
        guard canRemoveProfile(profileID) else { return }
        profiles.removeAll { $0.id == profileID }
        scheduleSave()
        Task {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: profileID)
            } catch {
                // Store still referenced in this session; wipe its contents instead.
                await clearWebsiteData(for: profileID)
            }
        }
    }

    /// Removes cookies, logins, storage and caches for one profile.
    func clearWebsiteData(for profileID: UUID) async {
        await dataStore(for: profileID).removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
        )
    }

    func clearAllWebsiteData() async {
        for profile in profiles { await clearWebsiteData(for: profile.id) }
    }

    func clearCaches() async {
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache,
        ]
        for profile in profiles {
            await dataStore(for: profile.id).removeData(ofTypes: types, modifiedSince: .distantPast)
        }
    }

    func clearRecentlyClosed() {
        recentlyClosed = []
        scheduleSave()
    }
}
