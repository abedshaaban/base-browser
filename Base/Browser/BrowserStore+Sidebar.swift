import SwiftUI

/// Store helpers used by the sidebar layout (showing it, space editing).
extension BrowserStore {
    func toggleSidebar() {
        withAnimation(.sidebar) { isSidebarVisible.toggle() }
    }

    /// Applies an edit (name, icon, color) to a space and persists it.
    /// Profile changes go through `setProfile(_:for:)`.
    func updateSpace(_ space: Space, _ change: (Space) -> Void) {
        change(space)
        scheduleSave()
    }

    /// Rename Space, in the space's header. A blank name leaves it as it was.
    func renameSpace(_ space: Space, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != space.name else { return }
        updateSpace(space) { $0.name = trimmed }
    }
}

extension Animation {
    /// Shared spring for showing, hiding and peeking the sidebar.
    static let sidebar = Animation.spring(response: 0.36, dampingFraction: 0.88)
}
