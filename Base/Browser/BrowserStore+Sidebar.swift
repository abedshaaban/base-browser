import SwiftUI

/// Store helpers used by the sidebar layout (drag & drop, space editing).
extension BrowserStore {
    func toggleSidebar() {
        withAnimation(.sidebar) { isSidebarVisible.toggle() }
    }

    /// Moves a tab within its space into the pinned or regular list at `index`
    /// (clamped). Used for live drag reordering, including pinning / unpinning by drag.
    func moveTab(_ tab: Tab, pinned: Bool, to index: Int) {
        guard let space = space(containing: tab) else { return }
        space.pinnedTabs.removeAll { $0.id == tab.id }
        space.tabs.removeAll { $0.id == tab.id }
        if pinned {
            space.pinnedTabs.insert(tab, at: min(max(index, 0), space.pinnedTabs.count))
        } else {
            space.tabs.insert(tab, at: min(max(index, 0), space.tabs.count))
        }
        scheduleSave()
    }

    /// Applies an edit (name, icon, color) to a space and persists it.
    /// Profile changes go through `setProfile(_:for:)`.
    func updateSpace(_ space: Space, _ change: (Space) -> Void) {
        change(space)
        scheduleSave()
    }
}

extension Animation {
    /// Shared spring for showing, hiding and peeking the sidebar.
    static let sidebar = Animation.spring(response: 0.36, dampingFraction: 0.88)
}
