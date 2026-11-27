import AppKit
import SwiftUI

// MARK: Shared pieces

/// Selected / hover background shared by rows and pinned tiles.
struct TabHighlight: View {
    let isSelected: Bool
    let isHovered: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if isSelected {
            shape
                .fill(colorScheme == .dark ? Color.white.opacity(0.2) : Color.white.opacity(0.85))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.08), radius: 1, y: 1)
        } else {
            shape.fill(.primary.opacity(isHovered ? 0.07 : 0))
        }
    }
}

/// A small button inside a sidebar row (the ×, the "/" back to a pinned page, the space's "•••").
/// It gets a rounded background of its own under the pointer, a little stronger while pressed, so
/// it reads as a separate target from the row around it. `.primary` keeps it visible on the white
/// selected row in light mode and on the translucent one in dark mode.
struct SidebarRowButtonStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.primary.opacity(configuration.isPressed ? 0.16 : isHovered ? 0.09 : 0))
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .pointerStyle(.link)
    }
}

/// The × on a sidebar row.
struct SidebarCloseButton: View {
    var help = "Close Tab"
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle(isHovered: isHovered))
        .foregroundStyle(.secondary)
        .onHover { isHovered = $0 }
        .help(help)
    }
}

/// Arc's "/" before the title of a pinned tab that has gone somewhere else. Clicking it goes back.
private struct PinnedPageMarker: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text("/")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 14, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle(isHovered: isHovered))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, -4)
        .onHover { isHovered = $0 }
        .help("Go Back to Pinned Page")
    }
}

/// Indentation per folder level in the pinned list.
let sidebarIndentStep: CGFloat = 14

// MARK: Rows

/// A tab row: in the regular list, or in the pinned list (`isPinnedToSpace`), where it may sit in
/// folders `depth` deep. A pinned row's × only puts the page away; the row stays, dimmed.
struct SidebarTabRow: View {
    let tab: Tab
    let space: Space
    var isPinnedToSpace = false
    var depth = 0
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var isHovered = false

    var body: some View {
        let isSelected = space.selectedTabID == tab.id
        // While something is held, the rows it passes over don't light up: the gap shows where it goes.
        let showsHover = isHovered && !state.drag.isActive
        // A pinned tab with no page has nothing to close, and looks put away until it is opened.
        let isUnloaded = isPinnedToSpace && tab.isSuspended && !isSelected
        // The address is the tooltip of the icon and title only: on the whole row it would also
        // cover the "/" and the ×, which have their own.
        let address = tab.url?.absoluteString ?? tab.displayTitle
        HStack(spacing: 8) {
            FaviconView(tab: tab)
                .help(address)
            if isPinnedToSpace, tab.hasLeftPinnedPage {
                PinnedPageMarker { store.goToPinnedPage(tab) }
            }
            Text(tab.displayTitle)
                .font(.system(size: 13))
                // As in Arc, titles are in the full text color: the highlight shows which is selected.
                // A put-away pinned tab is only a little softer, still easy to read.
                .foregroundStyle(.primary.opacity(isUnloaded ? 0.8 : 1))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(address)
            if showsHover, !isUnloaded {
                SidebarCloseButton(help: isPinnedToSpace ? "Unload Tab" : "Close Tab", action: close)
            }
        }
        .padding(.leading, 10 + CGFloat(depth) * sidebarIndentStep)
        .padding(.trailing, 6)
        .frame(height: SidebarDrag.rowHeight)
        .background(TabHighlight(isSelected: isSelected, isHovered: showsHover, cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.select(tab) }
        .pointerStyle(.link)
        .overlay { MiddleClickCatcher(action: close) }
        .contextMenu { SidebarTabMenuItems(tab: tab, space: space).systemAppearance() }
    }

    private func close() {
        withAnimation(.snappy(duration: 0.25)) { store.dismiss(tab) }
    }
}

/// A tile in the favorites grid (Arc's "favorites" look). Every space shows the same favorites, each
/// with its own selection: `space` is the one this grid is in.
struct SidebarPinnedTile: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var isHovered = false

    var body: some View {
        let isSelected = space.selectedTabID == tab.id
        let showsHover = isHovered && !state.drag.isActive
        FaviconView(tab: tab)
            .scaleEffect(1.15)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background {
                if isSelected {
                    TabHighlight(isSelected: true, isHovered: false, cornerRadius: 10)
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.primary.opacity(showsHover ? 0.1 : 0.05))
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture { store.select(tab) }
            .pointerStyle(.link)
            // Puts the page away, as ⌘W does: a favorite stays until it is unpinned or closed from its menu.
            .overlay { MiddleClickCatcher { store.dismiss(tab) } }
            .contextMenu { SidebarTabMenuItems(tab: tab, space: space).systemAppearance() }
            .help(tab.displayTitle)
    }
}

struct SidebarNewTabRow: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16, height: 16)
            Text("New Tab").font(.system(size: 13))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: SidebarDrag.rowHeight)
        .background(TabHighlight(isSelected: false, isHovered: isHovered && !state.drag.isActive, cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForNewTab() }
        .pointerStyle(.link)
        .help(ShortcutMap.current.hint("New Tab", .newTab))
    }
}

// MARK: Tab menu

/// Context menu for a tab row or pinned tile.
struct SidebarTabMenuItems: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Button("Reload Tab") { tab.reload() }
            .disabled(tab.isSuspended)
        TabPinMenuItems(tab: tab)
        if space.isPinnedToSpace(tab) {
            Divider()
            PinnedTabMenuItems(tab: tab, space: space)
        }
        Divider()
        Button("Duplicate Tab") { store.duplicate(tab) }
        Button("Copy Link") { store.copyLink(of: tab) }
            .disabled(tab.url == nil)
        // Every space has the favorites already.
        let others = store.isFavorite(tab) ? [] : store.spaces.filter { $0.id != space.id }
        if !others.isEmpty {
            Menu("Move to Space") {
                ForEach(others) { other in
                    Button { store.move(tab, to: other) } label: {
                        SpaceMenuLabel(title: other.name, icon: other.icon)
                    }
                }
            }
        }
        Divider()
        // Closes for good, pinned or not (a favorite too): the × on a pinned row only puts its page away.
        Button("Close Tab") { withAnimation(.snappy) { store.close(tab) } }
        Button("Close Other Tabs") { withAnimation(.snappy) { store.closeOtherTabs(keeping: tab) } }
            .disabled(!store.hasOtherTabs(than: tab))
        Button("Close Tabs Below") { withAnimation(.snappy) { store.closeTabs(after: tab) } }
            .disabled(!store.hasTabs(after: tab))
    }
}

/// Pin to Top, Pin to Space and Unpin: whichever apply to where the tab is. Shared with the top bar.
/// A favorite is pinned to, or unpinned into, the space showing.
struct TabPinMenuItems: View {
    let tab: Tab
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let section = store.section(of: tab)
        if section != .top {
            Button("Pin to Top") { withAnimation(.snappy) { store.pinToTop(tab) } }
        }
        if section != .space {
            Button("Pin to Space") { withAnimation(.snappy) { store.pinToSpace(tab) } }
        }
        if section != .unpinned {
            Button("Unpin") { withAnimation(.snappy) { store.unpin(tab) } }
        }
    }
}

/// The pinned page and folders, for a tab in the space's pinned list.
private struct PinnedTabMenuItems: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        Button("Go Back to Pinned Page") { store.goToPinnedPage(tab) }
            .disabled(!tab.hasLeftPinnedPage)
        Button("Update Pinned Address") { store.updatePinnedPage(of: tab) }
            .disabled(!tab.hasLeftPinnedPage)
        Divider()
        Button("Move to New Folder") {
            withAnimation(.snappy(duration: 0.25)) {
                if let folder = store.moveToNewFolder(tab) { state.renamingFolderID = folder.id }
            }
        }
        .disabled(!store.canMoveToNewFolder(tab))
        let parent = space.location(of: tab.id)?.parent
        let folders = space.allFolders.filter { $0.id != parent?.id }
        Menu("Move to Folder") {
            if parent != nil {
                Button("Out of Folder") { move(to: nil) }
                if !folders.isEmpty { Divider() }
            }
            ForEach(folders) { entry in
                Button(entry.title) { move(to: entry.folder) }
            }
        }
        .disabled(parent == nil && folders.isEmpty)
    }

    private func move(to folder: PinnedFolder?) {
        withAnimation(.snappy(duration: 0.25)) {
            folder?.isCollapsed = false
            store.pinToSpace(tab, in: folder)
        }
    }
}
