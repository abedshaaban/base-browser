import AppKit
import SwiftUI

/// A folder in the space's pinned list. Clicking it opens or closes it; double-clicking (or Rename
/// in its menu) edits its name in place.
struct SidebarFolderRow: View {
    let folder: PinnedFolder
    let space: Space
    let depth: Int
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @Environment(\.sidebarLook) private var look
    @State private var isHovered = false
    @State private var draftName = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        let isRenaming = state.renamingFolderID == folder.id
        let showsHover = isHovered && !isRenaming && !state.drag.isActive
        // A held item over the row goes into the folder.
        let isDropTarget = state.drag.target == .folder(folder.id)
        HStack(spacing: 8) {
            // SF Symbols has no open folder: the outline stands for open, the filled one for closed.
            Image(systemName: folder.isCollapsed ? "folder.fill" : "folder")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
            if isRenaming {
                TextField("Folder Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isNameFocused)
                    .onSubmit(finishRenaming)
                    .onExitCommand { state.renamingFolderID = nil }
                    .onAppear(perform: beginRenaming)
                    .onChange(of: isNameFocused) { _, focused in
                        if !focused { finishRenaming() }
                    }
            } else {
                Text(folder.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
                .frame(width: 20, height: 20)
                .opacity(showsHover ? 1 : 0)
        }
        .padding(.leading, 10 + CGFloat(depth) * sidebarIndentStep)
        .padding(.trailing, 6)
        .frame(height: SidebarDrag.rowHeight)
        .background {
            if isDropTarget {
                // The space's color, or the text's where that color is the sidebar's own.
                let color = look.showsAccent(space.colorHex) ? Color(hex: space.colorHex) : .primary
                RoundedRectangle(cornerRadius: 8)
                    .fill(color.opacity(0.18))
                    .strokeBorder(color.opacity(0.7), lineWidth: 1.5)
            } else {
                TabHighlight(isSelected: false, isHovered: showsHover, cornerRadius: 8)
            }
        }
        .animation(.easeOut(duration: 0.12), value: isDropTarget)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: clicked)
        // The name being edited shows the text cursor, as any text field does.
        .pointerStyle(isRenaming ? nil : .link)
        .contextMenu { SidebarFolderMenuItems(folder: folder, space: space).systemAppearance() }
        .help(folder.name)
    }

    /// Every click opens or closes the folder at once, rather than waiting to see whether a second
    /// click follows. The second click of a double-click undoes the first and starts renaming.
    private func clicked() {
        guard state.renamingFolderID != folder.id else { return }
        withAnimation(.snappy(duration: 0.25)) { store.toggleCollapsed(folder) }
        if NSApp.currentEvent?.clickCount == 2 { state.renamingFolderID = folder.id }
    }

    private func beginRenaming() {
        draftName = folder.name
        // The field takes the keyboard once it is in the window.
        DispatchQueue.main.async { isNameFocused = true }
    }

    private func finishRenaming() {
        guard state.renamingFolderID == folder.id else { return }
        store.renameFolder(folder, to: draftName)
        state.renamingFolderID = nil
    }
}

/// Context menu for a pinned folder.
private struct SidebarFolderMenuItems: View {
    let folder: PinnedFolder
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        Button(folder.isCollapsed ? "Expand Folder" : "Collapse Folder") {
            withAnimation(.snappy(duration: 0.25)) { store.toggleCollapsed(folder) }
        }
        Button("Rename Folder") { state.renamingFolderID = folder.id }
        Button("New Folder Inside") {
            withAnimation(.snappy(duration: 0.25)) {
                folder.isCollapsed = false
                if let created = store.newFolder(in: space, parent: folder) { state.renamingFolderID = created.id }
            }
        }
        .disabled(!space.canAddFolder(in: folder))
        let parent = space.location(of: folder.id)?.parent
        // Only the places this folder fits: not inside itself, and not past three levels.
        let targets = space.allFolders.filter { $0.id != parent?.id && space.canPlace(.folder(folder), in: $0.folder) }
        Menu("Move to Folder") {
            if parent != nil {
                Button("Out of Folder") { move(to: nil) }
                if !targets.isEmpty { Divider() }
            }
            ForEach(targets) { entry in
                Button(entry.title) { move(to: entry.folder) }
            }
        }
        .disabled(parent == nil && targets.isEmpty)
        Divider()
        Button("Delete Folder…", role: .destructive) {
            if folder.allTabs.isEmpty {
                withAnimation(.snappy(duration: 0.25)) { store.deleteFolder(folder, in: space, closingTabs: true) }
            } else {
                state.deletingFolderID = folder.id
            }
        }
    }

    private func move(to target: PinnedFolder?) {
        withAnimation(.snappy(duration: 0.25)) {
            target?.isCollapsed = false
            store.movePinnedItem(folder.id, in: space, to: target, at: space.children(of: target).count)
        }
    }
}
