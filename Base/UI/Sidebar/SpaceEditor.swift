import SwiftUI

/// Context menu items for a space (switcher icon or the space's tab list).
/// Full editing happens in the space pop-up (`SpaceEditorOverlay`).
struct SpaceMenuItems: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        Button("Edit Space…") { store.presentSpaceEditor(.edit(space.id)) }
        Button("New Space…") { store.presentSpaceEditor(.create) }
        Divider()
        Button("Delete Space…", role: .destructive) {
            if space.allTabs.isEmpty { store.deleteSpace(space) } else { state.deletingSpaceID = space.id }
        }
        .disabled(store.spaces.count < 2)
    }
}
