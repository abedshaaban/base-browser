import SwiftUI

/// Context menu items for a space. In its own list (`inList`: the "•••" by its name, or a right-click
/// on its name or anywhere in the list) it also has what is done right there: renaming in place,
/// the icon picker by its name, and a new folder. The switcher icon has the rest.
/// Full editing happens in the space pop-up (`SpaceEditorOverlay`).
struct SpaceMenuItems: View {
    let space: Space
    var inList = false
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        if inList {
            Button("Rename Space") { state.renamingSpaceID = space.id }
            Button("Change Icon…") { state.changingIconSpaceID = space.id }
            Button("Change Color…") { state.changingColorSpaceID = space.id }
        }
        Button("Edit Space…") { store.presentSpaceEditor(.edit(space.id)) }
        if inList {
            Button("New Folder") {
                withAnimation(.snappy(duration: 0.25)) {
                    // Opened, or the new folder couldn't be seen to be named.
                    if space.isPinnedListCollapsed { store.togglePinnedListCollapsed(in: space) }
                    if let folder = store.newFolder(in: space) { state.renamingFolderID = folder.id }
                }
            }
        }
        Divider()
        Button("New Space…") { store.presentSpaceEditor(.create) }
        Button("Delete Space…", role: .destructive) {
            if space.allTabs.isEmpty { store.deleteSpace(space) } else { state.deletingSpaceID = space.id }
        }
        .disabled(store.spaces.count < 2)
    }
}
