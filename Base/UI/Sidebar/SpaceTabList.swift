import AppKit
import SwiftUI

/// One space's tabs: name header, pinned favicon grid, divider, "New Tab" and the regular tab rows.
/// Tabs can be dragged to reorder, and between the pinned grid and the regular list.
struct SpaceTabList: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    private static let gridColumns = [GridItem(.adaptive(minimum: 46, maximum: 120), spacing: 6)]

    var body: some View {
        ScrollView(.vertical) {
            // Lazy: with hundreds of tabs only the rows in view are built and kept up to date.
            LazyVStack(alignment: .leading, spacing: 2) {
                SpaceHeader(space: space)

                if !space.pinnedTabs.isEmpty {
                    LazyVGrid(columns: Self.gridColumns, spacing: 6) {
                        ForEach(space.pinnedTabs) { tab in
                            reorderable(SidebarPinnedTile(tab: tab, space: space), tab: tab, pinned: true)
                        }
                    }
                    .padding(.bottom, 4)
                }

                // Divider doubles as a drop zone: drop here to pin (or unpin when coming from the grid).
                Rectangle()
                    .fill(.primary.opacity(0.1))
                    .frame(height: 1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .onDrop(of: [.text], delegate: dropDelegate(target: nil, pinned: !isDraggingPinned))

                SidebarNewTabRow()
                    .onDrop(of: [.text], delegate: dropDelegate(target: nil, pinned: false))

                ForEach(space.tabs) { tab in
                    reorderable(SidebarTabRow(tab: tab, space: space), tab: tab, pinned: false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .animation(.snappy(duration: 0.25), value: space.pinnedTabs.map(\.id))
            .animation(.snappy(duration: 0.25), value: space.tabs.map(\.id))
        }
        .scrollIndicators(.never)
        .contextMenu { SpaceMenuItems(space: space) }
    }

    private var isDraggingPinned: Bool {
        state.draggingTabID.map { id in space.pinnedTabs.contains { $0.id == id } } ?? false
    }

    private func reorderable(_ view: some View, tab: Tab, pinned: Bool) -> some View {
        view
            .onDrag {
                state.draggingTabID = tab.id
                return NSItemProvider(object: (tab.url?.absoluteString ?? tab.displayTitle) as NSString)
            }
            .onDrop(of: [.text], delegate: dropDelegate(target: tab, pinned: pinned))
    }

    private func dropDelegate(target: Tab?, pinned: Bool) -> SidebarTabDropDelegate {
        SidebarTabDropDelegate(target: target, pinned: pinned, space: space, store: store, state: state)
    }
}

/// Live reordering: as a dragged tab enters another tab, it takes that tab's place.
/// With no target, the tab moves to the end of the pinned grid / start of the regular list.
private struct SidebarTabDropDelegate: DropDelegate {
    let target: Tab?
    let pinned: Bool
    let space: Space
    let store: BrowserStore
    let state: SidebarState

    func dropEntered(info: DropInfo) {
        guard let id = state.draggingTabID, id != target?.id,
              let dragged = space.allTabs.first(where: { $0.id == id }) else { return }
        let list = pinned ? space.pinnedTabs : space.tabs
        let index: Int
        if let target {
            guard let targetIndex = list.firstIndex(where: { $0.id == target.id }) else { return }
            index = targetIndex
        } else {
            index = pinned ? list.count : 0
        }
        if space.isPinned(dragged) == pinned, list.firstIndex(where: { $0.id == id }) == index { return }
        withAnimation(.snappy(duration: 0.25)) { store.moveTab(dragged, pinned: pinned, to: index) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        state.draggingTabID = nil
        return true
    }
}

// MARK: Header & rows

private struct SpaceHeader: View {
    let space: Space

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: space.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(hex: space.colorHex))
            Text(space.name.isEmpty ? "Untitled Space" : space.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }
}

/// Selected / hover background shared by rows and pinned tiles.
private struct TabHighlight: View {
    let isSelected: Bool
    let isHovered: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if isSelected {
            shape
                .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.8))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.08), radius: 1, y: 1)
        } else {
            shape.fill(.primary.opacity(isHovered ? 0.07 : 0))
        }
    }
}

struct SidebarTabRow: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store
    @State private var isHovered = false

    var body: some View {
        let isSelected = space.selectedTabID == tab.id
        HStack(spacing: 8) {
            FaviconView(tab: tab)
            Text(tab.displayTitle)
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if isHovered {
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Close Tab")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 34)
        .background(TabHighlight(isSelected: isSelected, isHovered: isHovered, cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.select(tab) }
        .overlay { MiddleClickCatcher(action: close) }
        .contextMenu { SidebarTabMenuItems(tab: tab, space: space) }
        .help(tab.url?.absoluteString ?? tab.displayTitle)
    }

    private func close() {
        withAnimation(.snappy(duration: 0.25)) { store.close(tab) }
    }
}

/// Pinned tab tile (Arc "favorites" look).
struct SidebarPinnedTile: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let isSelected = space.selectedTabID == tab.id
        FaviconView(tab: tab)
            .scaleEffect(1.15)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background {
                if isSelected {
                    TabHighlight(isSelected: true, isHovered: false, cornerRadius: 10)
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.primary.opacity(isHovered ? 0.1 : 0.05))
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture { store.select(tab) }
            .overlay { MiddleClickCatcher { withAnimation(.snappy) { store.close(tab) } } }
            .contextMenu { SidebarTabMenuItems(tab: tab, space: space) }
            .help(tab.displayTitle)
    }
}

private struct SidebarNewTabRow: View {
    @Environment(BrowserStore.self) private var store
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
        .frame(height: 34)
        .background(TabHighlight(isSelected: false, isHovered: isHovered, cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForNewTab() }
        .help(ShortcutMap.current.hint("New Tab", .newTab))
    }
}

/// Context menu for a tab row or pinned tile.
private struct SidebarTabMenuItems: View {
    let tab: Tab
    let space: Space
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Button("Reload Tab") { tab.reload() }
            .disabled(tab.isSuspended)
        Button(space.isPinned(tab) ? "Unpin Tab" : "Pin Tab") {
            withAnimation(.snappy) { store.togglePin(tab) }
        }
        Button("Duplicate Tab") { store.duplicate(tab) }
        Button("Copy Link") { store.copyLink(of: tab) }
            .disabled(tab.url == nil)
        let others = store.spaces.filter { $0.id != space.id }
        if !others.isEmpty {
            Menu("Move to Space") {
                ForEach(others) { other in
                    Button { store.move(tab, to: other) } label: {
                        Label(other.name, systemImage: other.icon)
                    }
                }
            }
        }
        Divider()
        Button("Close Tab") { withAnimation(.snappy) { store.close(tab) } }
        Button("Close Other Tabs") { withAnimation(.snappy) { store.closeOtherTabs(keeping: tab) } }
            .disabled(!store.hasOtherTabs(than: tab))
        Button("Close Tabs Below") { withAnimation(.snappy) { store.closeTabs(after: tab) } }
            .disabled(!store.hasTabs(after: tab))
    }
}
