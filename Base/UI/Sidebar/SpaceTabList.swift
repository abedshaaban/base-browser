import AppKit
import SwiftUI

/// One space's tabs, top to bottom: the space's name, its pinned list with its folders (which the
/// name folds away), a divider, "New Tab" and the regular tab rows. The favorites every space shares
/// are above it, outside the pages that slide between spaces (see `SidebarFavoritesGrid`). Tabs (and
/// pinned folders) can be dragged to reorder, and between the three places (see `SidebarDrag`):
/// while one is held, it is out of the lists, and a gap opens where it would land.
struct SpaceTabList: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let held = state.drag.item
        // The held item is out of every space's lists; the gap only opens in the space showing.
        let target = space.id == store.activeSpaceID ? state.drag.target : nil
        let pinnedRows = PinnedRow.rows(in: space, hiding: held, gap: target?.pinnedGap(in: space))
        let tabs = SidebarTabSlot.slots(space.tabs, hiding: held, gap: target?.regularGap, gapID: SidebarTabSlot.tabGapID)
        let animation: Animation? = reduceMotion ? nil : .snappy(duration: 0.25)
        SidebarDragScrollView(space: space) {
            // Lazy: with hundreds of tabs only the rows in view are built and kept up to date.
            LazyVStack(alignment: .leading, spacing: 2) {
                // The space's name sits right under the favorites, as in Arc. A tab held over it goes
                // to the end of the favorites grid, which has nothing else to hold it over while it is empty.
                SpaceHeader(space: space)
                    .sidebarDragSlot(.header, in: space)

                ForEach(pinnedRows) { row in
                    pinnedRow(row)
                }

                // The divider is the line between pinned and not: a tab held over its top half goes to
                // the end of the pinned list, over its bottom half to the top of the regular tabs.
                SidebarTabsDivider(space: space)
                    .sidebarDragSlot(.divider, in: space)

                SidebarNewTabRow()
                    .sidebarDragSlot(.newTab, in: space)

                ForEach(tabs) { slot in
                    switch slot {
                    case .tab(let tab):
                        SidebarTabRow(tab: tab, space: space)
                            .sidebarDragSlot(.tab(tab.id), in: space)
                    case .gap:
                        SidebarDropGap()
                            .sidebarDragSlot(.tabGap, in: space)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .animation(animation, value: pinnedRows.map(\.id))
            .animation(animation, value: tabs.map(\.id))
        }
        .scrollIndicators(.never)
        .sidebarDragSlot(.list, in: space)
        // Also the menu of the space's name, which has nothing of its own over this.
        .contextMenu { SpaceMenuItems(space: space, inList: true).systemAppearance() }
        .confirmationDialog(deletingFolderTitle, isPresented: isDeletingFolder) {
            if let folder = deletingFolder {
                Button("Close Tabs", role: .destructive) { deleteFolder(folder, closingTabs: true) }
                Button("Keep Tabs") { deleteFolder(folder, closingTabs: false) }
            }
        } message: {
            Text("Its tabs can close with it, or move out of the folder and stay pinned.")
        }
    }

    @ViewBuilder
    private func pinnedRow(_ row: PinnedRow) -> some View {
        switch row.item {
        case .tab(let tab):
            SidebarTabRow(tab: tab, space: space, isPinnedToSpace: true, depth: row.depth)
                .sidebarDragSlot(.row(tab.id), in: space)
        case .folder(let folder):
            SidebarFolderRow(folder: folder, space: space, depth: row.depth)
                .sidebarDragSlot(.row(folder.id), in: space)
        case nil:
            SidebarDropGap()
                .sidebarDragSlot(.rowGap, in: space)
        }
    }

    // MARK: Deleting a folder

    /// Only the list of the space that has the folder asks; every space's list is in the sidebar at once.
    private var deletingFolder: PinnedFolder? {
        state.deletingFolderID.flatMap(space.folder(id:))
    }

    private var deletingFolderTitle: String {
        "Delete “\(deletingFolder?.name ?? "Folder")”?"
    }

    private var isDeletingFolder: Binding<Bool> {
        Binding(get: { deletingFolder != nil }, set: { if !$0 { state.deletingFolderID = nil } })
    }

    private func deleteFolder(_ folder: PinnedFolder, closingTabs: Bool) {
        withAnimation(.snappy(duration: 0.25)) { store.deleteFolder(folder, in: space, closingTabs: closingTabs) }
        state.deletingFolderID = nil
    }
}

/// The favorites, the same in every space: drawn once above the spaces' pages, so they stay put
/// while the pages slide from one space to the next, as in Arc. Each tile shows whether it is the
/// tab selected in the space showing. Hidden with no favorites, except while a held favorite keeps
/// its room (see `SidebarFavorites.slots`).
struct SidebarFavoritesGrid: View {
    let tiles: [SidebarTabSlot]
    @Environment(BrowserStore.self) private var store

    private static let columns = [GridItem(.adaptive(minimum: 46, maximum: 120), spacing: 6)]
    private static let tileHeight: CGFloat = 42

    var body: some View {
        let space = store.activeSpace
        LazyVGrid(columns: Self.columns, spacing: 6) {
            ForEach(tiles) { slot in
                switch slot {
                case .tab(let tab):
                    SidebarPinnedTile(tab: tab, space: space)
                        .sidebarDragFavoritesSlot(.tile(tab.id))
                case .gap:
                    SidebarDropGap(height: Self.tileHeight)
                        .sidebarDragFavoritesSlot(.tileGap)
                }
            }
        }
        .frame(minHeight: Self.tileHeight, alignment: .top)
        // As far from the space's name below as the rows are from one another.
        .padding(.top, 4)
        .padding(.bottom, 8)
        .padding(.horizontal, 8)
        // Around the tiles too, the full width of the sidebar, as the space's list is.
        .contentShape(Rectangle())
        .sidebarDragFavoritesSlot(.grid)
        .contextMenu { SpaceMenuItems(space: space, inList: true).systemAppearance() }
    }
}

/// The favorites as the sidebar shows them.
enum SidebarFavorites {
    /// The tiles with a held tab (`held`) left out and the gap at `gap`. Nil: no grid. A favorite
    /// that is held keeps the grid's room, even when it was the only one: the rows below don't jump
    /// up under the pointer.
    static func slots(_ favorites: [Tab], hiding held: SidebarDragItem?, gap: Int?, isFavorite: (Tab) -> Bool) -> [SidebarTabSlot]? {
        let tiles = SidebarTabSlot.slots(favorites, hiding: held, gap: gap, gapID: SidebarTabSlot.tileGapID)
        let keepsGrid = held?.tab.map(isFavorite) ?? false
        return tiles.isEmpty && !keepsGrid ? nil : tiles
    }
}

/// One row of the pinned list as the sidebar shows it: a tab or folder and how deep it sits, or the
/// gap a held item would drop into.
struct PinnedRow: Identifiable {
    /// Nil for the gap.
    let item: PinnedItem?
    let depth: Int

    static let gapID = UUID()

    var id: UUID { item?.id ?? Self.gapID }

    /// The pinned list, top to bottom, with what closed folders hold left out, and all of it while the
    /// list is folded away under the space's name. The tab that is showing stays in sight even
    /// inside a closed folder, as in Arc. A held item (`held`) is left out, with what it holds, and
    /// the gap shows at `gap` wherever that is.
    static func rows(in space: Space, hiding held: SidebarDragItem? = nil, gap: PinnedLocation? = nil) -> [PinnedRow] {
        func rows(_ items: [PinnedItem], in parent: PinnedFolder?, depth: Int, isHidden: Bool) -> [PinnedRow] {
            let items = items.filter { held?.hides($0.id) != true }
            let gapIndex = gap.flatMap { $0.parent?.id == parent?.id ? min(max($0.index, 0), items.count) : nil }
            let gapRow = PinnedRow(item: nil, depth: depth)
            var result: [PinnedRow] = []
            for (index, item) in items.enumerated() {
                if index == gapIndex { result.append(gapRow) }
                switch item {
                case .tab(let tab):
                    if !isHidden || tab.id == space.selectedTabID { result.append(PinnedRow(item: item, depth: depth)) }
                case .folder(let folder):
                    if !isHidden { result.append(PinnedRow(item: item, depth: depth)) }
                    result += rows(folder.children, in: folder, depth: depth + 1, isHidden: isHidden || folder.isCollapsed)
                }
            }
            if gapIndex == items.count { result.append(gapRow) }
            return result
        }
        return rows(space.pinnedItems, in: nil, depth: 0, isHidden: space.isPinnedListCollapsed)
    }
}
