import Foundation

/// Pinning: the favorites grid every space shares ("Pin to Top"), each space's pinned list with its
/// folders ("Pin to Space"), and the pinned page those tabs go back to.
extension BrowserStore {
    // MARK: Between the three places

    /// Adds a tab to the end of the favorites. It keeps its profile, the one of the space it was in.
    func pinToTop(_ tab: Tab) {
        guard let space = space(containing: tab) else { return }
        space.detach(tab)
        tab.pinnedPage = nil
        favorites.append(tab)
        scheduleSave()
    }

    /// Adds a tab to the pinned list of the space it is in (a favorite: the one showing): at the end
    /// of `folder`, or of the list itself. The page it shows now is the one it goes back to. A list
    /// folded away under the space's name opens, so the tab doesn't vanish from sight.
    func pinToSpace(_ tab: Tab, in folder: PinnedFolder? = nil) {
        guard let space = space(showing: tab) else { return }
        space.isPinnedListCollapsed = false
        let index = space.children(of: folder).count
        movePinnedItem(tab.id, in: space, to: folder, at: index)
    }

    /// Back to the top of the regular tabs of its space, from the pinned list; from the favorites,
    /// to the regular tabs of the space showing.
    func unpin(_ tab: Tab) {
        guard let space = space(showing: tab), section(of: tab) != .unpinned else { return }
        take(tab, into: space)
        tab.pinnedPage = nil
        space.tabs.insert(tab, at: 0)
        scheduleSave()
    }

    /// Moves a tab into the favorites or its space's regular tabs at `index` (clamped). Used for live
    /// drag reordering, including pinning / unpinning by drag. A favorite going to the regular tabs
    /// goes to `space`'s, by default the one showing.
    func moveTab(_ tab: Tab, pinned: Bool, to index: Int, in space: Space? = nil) {
        guard let home = self.space(containing: tab) ?? (isFavorite(tab) ? space ?? activeSpace : nil) else { return }
        take(tab, into: pinned ? nil : home)
        tab.pinnedPage = nil
        if pinned {
            favorites.insert(tab, at: min(max(index, 0), favorites.count))
        } else {
            home.tabs.insert(tab, at: min(max(index, 0), home.tabs.count))
        }
        scheduleSave()
    }

    /// Puts a tab or folder at `index` (clamped) in `parent` (nil: the top of the pinned list). A tab
    /// may come from anywhere in the space or from the favorites, and is then pinned to the space.
    /// False, with nothing changed, for a move the folder limits don't allow: a folder into itself,
    /// or nested past three deep.
    @discardableResult
    func movePinnedItem(_ id: UUID, in space: Space, to parent: PinnedFolder?, at index: Int) -> Bool {
        let item: PinnedItem
        if let existing = space.pinnedItem(id: id) {
            item = existing
        } else if let tab = tabs(in: space).first(where: { $0.id == id }) {
            item = .tab(tab)
        } else {
            return false
        }
        guard space.canPlace(item, in: parent) else { return false }
        if let tab = item.tab {
            if !space.isPinnedToSpace(tab) { tab.pinnedPage = tab.url.map { PinnedPage(url: $0, title: tab.title) } }
            take(tab, into: space)
        } else {
            space.removePinnedItem(id: id)
        }
        space.insertPinnedItem(item, in: parent, at: index)
        scheduleSave()
        return true
    }

    /// Takes a tab out of where it is, on its way to `destination` (nil: the favorites). A favorite
    /// can be showing in other spaces too, and won't be in them any more: they move on to another
    /// tab. One only moving within the favorites stays a favorite, and stays showing wherever it is.
    /// It keeps its profile, and with it the page it has open.
    private func take(_ tab: Tab, into destination: Space?) {
        if isFavorite(tab), let destination {
            for space in spaces where space.id != destination.id && space.selectedTabID == tab.id {
                reselect(in: space, leaving: [tab.id])
            }
        }
        detach(tab)
    }

    // MARK: Closing and the pinned page

    /// The × on a row, ⌘W, a page closing itself: a favorite or a tab pinned to its space has its page
    /// put away and stays; any other tab closes.
    func dismiss(_ tab: Tab) {
        if isFavorite(tab) || space(containing: tab)?.isPinnedToSpace(tab) == true { unload(tab) } else { close(tab) }
    }

    /// Puts a pinned tab's page away, the way suspending an idle tab does, and takes it back to its
    /// pinned page for when it is next selected. Wherever it was showing (a favorite can be in
    /// several spaces), another tab takes its place (see `reselect`).
    func unload(_ tab: Tab) {
        guard isFavorite(tab) || space(containing: tab) != nil else { return }
        tab.suspend()
        tab.startOverAtPinnedPage()
        for space in spaces where space.selectedTabID == tab.id {
            reselect(in: space, leaving: [tab.id])
        }
        scheduleSave()
    }

    /// Makes a space show what `nextTab` picks once the tabs in `leaving` stop showing there.
    func reselect(in space: Space, leaving: Set<UUID>) {
        let next = nextTab(in: space, leaving: leaving)
        if let next, space.id == activeSpaceID { select(next) } else { space.selectedTabID = next?.id }
    }

    /// What a space shows once the tabs in `leaving` stop showing there: the most recently used tab
    /// that still has its page, so nothing starts loading that the user didn't ask for, else the
    /// most recently used regular tab. Nil when neither is left.
    func nextTab(in space: Space, leaving: Set<UUID>) -> Tab? {
        let others = tabs(in: space).filter { !leaving.contains($0.id) }
        let live = others.filter { !$0.isSuspended }.max { $0.lastActiveAt < $1.lastActiveAt }
        return live ?? space.tabs.filter { !leaving.contains($0.id) }.max { $0.lastActiveAt < $1.lastActiveAt }
    }

    /// The "/" on a row, or the menu: shows the tab's pinned page again.
    func goToPinnedPage(_ tab: Tab) {
        guard tab.pinnedPage != nil else { return }
        tab.goToPinnedPage()
        select(tab)
        scheduleSave()
    }

    /// Makes the page the tab is showing its pinned page.
    func updatePinnedPage(of tab: Tab) {
        guard tab.pinnedPage != nil, let url = tab.url else { return }
        tab.pinnedPage = PinnedPage(url: url, title: tab.title)
        scheduleSave()
    }

    /// "Clear", by the line above "New Tab": closes every regular tab of the space. Favorites and
    /// pinned tabs stay. The tabs go to the reopen list top first, so reopening them one at a time
    /// (⇧⌘T) puts them back in the order they were in.
    func clearTabs(in space: Space) {
        let closing = space.tabs
        guard !closing.isEmpty else { return }
        let ids = Set(closing.map(\.id))
        if let selected = space.selectedTabID, ids.contains(selected) { reselect(in: space, leaving: ids) }
        closing.forEach { close($0) }
    }

    // MARK: Folders

    /// A new folder at `index` in `parent` (by default the end), with `tab` in it if one is given.
    /// Nil when `parent` is already as deep as folders go.
    @discardableResult
    func newFolder(in space: Space, parent: PinnedFolder? = nil, at index: Int? = nil, containing tab: Tab? = nil) -> PinnedFolder? {
        guard space.canAddFolder(in: parent) else { return nil }
        let folder = PinnedFolder()
        space.insertPinnedItem(.folder(folder), in: parent, at: index ?? space.children(of: parent).count)
        if let tab { movePinnedItem(tab.id, in: space, to: folder, at: 0) }
        scheduleSave()
        return folder
    }

    /// "Move to New Folder": a folder takes the tab's place in the pinned list, with the tab inside.
    /// A tab from elsewhere gets its folder at the end of the list.
    @discardableResult
    func moveToNewFolder(_ tab: Tab) -> PinnedFolder? {
        guard let space = space(containing: tab) else { return nil }
        let location = space.location(of: tab.id)
        return newFolder(in: space, parent: location?.parent, at: location?.index, containing: tab)
    }

    /// Whether "Move to New Folder" has room for a folder where the tab is.
    func canMoveToNewFolder(_ tab: Tab) -> Bool {
        guard let space = space(containing: tab) else { return false }
        return space.canAddFolder(in: space.location(of: tab.id)?.parent)
    }

    func renameFolder(_ folder: PinnedFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != folder.name else { return }
        folder.name = trimmed
        scheduleSave()
    }

    func toggleCollapsed(_ folder: PinnedFolder) {
        folder.isCollapsed.toggle()
        scheduleSave()
    }

    /// Folds a space's pinned list away under its name, or opens it again.
    func togglePinnedListCollapsed(in space: Space) {
        space.isPinnedListCollapsed.toggle()
        scheduleSave()
    }

    /// Removes a folder. `closingTabs`: the tabs inside close too (and can be reopened like any
    /// closed tab); otherwise everything in it moves up into its place, in the same order.
    func deleteFolder(_ folder: PinnedFolder, in space: Space, closingTabs: Bool) {
        guard let location = space.location(of: folder.id) else { return }
        if closingTabs {
            folder.allTabs.reversed().forEach { close($0) }
            space.removePinnedItem(id: folder.id)
        } else {
            space.editChildren(of: location.parent) { $0.replaceSubrange(location.index...location.index, with: folder.children) }
        }
        scheduleSave()
    }
}
