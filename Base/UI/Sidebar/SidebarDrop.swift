import Foundation

// The rules of dragging in the sidebar, apart from any view: what is dragged, where it would land
// for a pointer over the lists, how the lists look with a gap there, and what dropping it does to
// the store. `SidebarDrag` feeds these with the pointer and the places the rows were laid out.

/// A tab (a favorite, pinned to the space or a regular one) or a pinned folder, picked up in the sidebar.
enum SidebarDragItem {
    case tab(Tab)
    case folder(PinnedFolder)

    init(_ item: PinnedItem) {
        switch item {
        case .tab(let tab): self = .tab(tab)
        case .folder(let folder): self = .folder(folder)
        }
    }

    var id: UUID {
        switch self {
        case .tab(let tab): tab.id
        case .folder(let folder): folder.id
        }
    }

    var tab: Tab? { if case .tab(let tab) = self { tab } else { nil } }
    var folder: PinnedFolder? { if case .folder(let folder) = self { folder } else { nil } }

    var pinnedItem: PinnedItem {
        switch self {
        case .tab(let tab): .tab(tab)
        case .folder(let folder): .folder(folder)
        }
    }

    /// What the item was handed to other apps as when sidebar rows were dragged with the system's drag.
    var label: String {
        switch self {
        case .tab(let tab): tab.url?.absoluteString ?? tab.displayTitle
        case .folder(let folder): folder.name
        }
    }

    /// True for the item itself and, for a folder, everything in it: none of it shows while it is held.
    func hides(_ id: UUID) -> Bool {
        folder?.encloses(id) ?? (id == self.id)
    }
}

/// Where a dragged tab or folder would land. Indexes count places as if the dragged item were
/// already out of its list, the way the store's moves count them.
enum SidebarDropTarget: Equatable {
    /// In the favorites grid.
    case favorites(Int)
    /// In the pinned list: in a folder (`parent`), or at the top level (nil).
    case pinned(parent: UUID?, index: Int)
    /// Onto a folder's row: into the folder, first in an open one and last in a closed one, which
    /// springs open if the pointer stays.
    case folder(UUID)
    /// In the regular tabs.
    case regular(Int)
    /// A space's icon in the switcher: dropped there, the tab moves to that space; held there, the
    /// space opens so the tab can be carried into its lists.
    case space(UUID)

    /// The part of the sidebar it is in. The trackpad taps when the pointer goes from one to another.
    enum Zone: Equatable {
        case grid, pinned, folder(UUID), regular, space(UUID)
    }

    var zone: Zone {
        switch self {
        case .favorites: .grid
        case .pinned: .pinned
        case .folder(let id): .folder(id)
        case .regular: .regular
        case .space(let id): .space(id)
        }
    }

    /// In the space's lists, as opposed to on an icon of the switcher.
    var isInList: Bool {
        if case .space = self { false } else { true }
    }

    /// Where the gap opens in the pinned list. None onto a closed folder: the folder lights up instead.
    func pinnedGap(in space: Space) -> PinnedLocation? {
        switch self {
        case .pinned(let parentID, let index):
            guard let parentID else { return PinnedLocation(parent: nil, index: index) }
            return space.folder(id: parentID).map { PinnedLocation(parent: $0, index: index) }
        case .folder(let id):
            guard let folder = space.folder(id: id), !folder.isCollapsed else { return nil }
            return PinnedLocation(parent: folder, index: 0)
        default:
            return nil
        }
    }

    var favoritesGap: Int? { if case .favorites(let index) = self { index } else { nil } }
    var regularGap: Int? { if case .regular(let index) = self { index } else { nil } }
}

/// The parts of a space's list the pointer can be over, each reported with its frame.
enum SidebarSlot: Hashable {
    /// The scroll view: the part of the list in sight.
    case list
    /// The favorites grid, with the room around it.
    case grid
    case tile(UUID)
    case tileGap
    /// The space's name, under the favorites: the end of the grid.
    case header
    /// A row of the pinned list: a tab or a folder.
    case row(UUID)
    case rowGap
    /// The line above "New Tab": its top half is the end of the pinned list, its bottom half the
    /// top of the regular tabs.
    case divider
    case newTab
    /// A regular tab's row.
    case tab(UUID)
    case tabGap
}

// MARK: Where it would land

/// Works out the drop target for a pointer over the sidebar from the frames the rows were laid out
/// in. The rows answer by halves (the top half of a row means before it, the bottom half after it),
/// and over the gap nothing changes. So when a gap opens and the rows move apart, the pointer ends
/// up over the gap rather than over a row that would send the gap back: the list never flickers.
struct SidebarDropResolver {
    let item: SidebarDragItem
    /// The space showing: the one whose lists the pointer is over.
    let space: Space
    let favorites: [Tab]
    let frames: [SidebarSlot: CGRect]
    var spaceIcons: [UUID: CGRect] = [:]

    /// The top of a folder's row that means "before the folder" rather than "into it".
    static let folderLeadingEdge: CGFloat = 10

    func target(at point: CGPoint, current: SidebarDropTarget?) -> SidebarDropTarget? {
        if let icon = spaceIcons.first(where: { $0.value.insetBy(dx: -2, dy: -2).contains(point) }) {
            // Folders stay in their space's pinned list.
            return item.tab == nil ? nil : .space(icon.key)
        }
        // The favorites are above the space's list, not in it.
        let inGrid = frames[.grid]?.contains(point) == true
        guard inGrid || frames[.list]?.contains(point) == true else { return nil }
        // Folders only move within the pinned list of the space they are in.
        if item.folder != nil, space.location(of: item.id) == nil { return nil }
        let current = current?.isInList == true ? current : nil

        if inGrid { return gridTarget(at: point, current: current) }
        if let header = frames[.header], spans(header, point) {
            return item.tab == nil ? nil : .favorites(favorites.count { !item.hides($0.id) })
        }
        return rowTarget(at: point, current: current)
    }

    /// Over the rows below the space's name: the pinned list, the divider, "New Tab", the regular tabs.
    private func rowTarget(at point: CGPoint, current: SidebarDropTarget?) -> SidebarDropTarget? {
        if [SidebarSlot.rowGap, .tabGap].contains(where: { frames[$0].map { spans($0, point) } ?? false }) { return current }
        for (slot, frame) in frames where spans(frame, point) {
            switch slot {
            case .row(let id) where !item.hides(id):
                return pinnedTarget(over: id, frame: frame, at: point)
            case .tab(let id) where id != item.id:
                return regularTarget(over: id, frame: frame, at: point)
            case .divider:
                return point.y < frame.midY ? pinnedEnd : regularTarget(at: 0)
            case .newTab:
                return regularTarget(at: 0)
            default:
                continue
            }
        }
        // Under the last row: the end of the regular tabs.
        let rows = frames.filter { slot, _ in slot != .list }.values
        if let bottom = rows.map(\.maxY).max(), point.y >= bottom {
            return regularTarget(at: space.tabs.count { $0.id != item.id })
        }
        // Between rows: where it was.
        return current
    }

    private func spans(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.y >= frame.minY && point.y < frame.maxY
    }

    // MARK: The grid

    private func gridTarget(at point: CGPoint, current: SidebarDropTarget?) -> SidebarDropTarget? {
        guard item.tab != nil else { return nil }
        let tiles = favorites.filter { !item.hides($0.id) }
        if let gap = frames[.tileGap], gap.insetBy(dx: -3, dy: -3).contains(point), current?.favoritesGap != nil { return current }
        let placed = tiles.enumerated().compactMap { index, tab in frames[.tile(tab.id)].map { (index: index, frame: $0) } }
        if let over = placed.first(where: { $0.frame.insetBy(dx: -3, dy: -3).contains(point) }) {
            return .favorites(point.x < over.frame.midX ? over.index : over.index + 1)
        }
        // Past the last tile (below its row, or after it in its row): the end of the grid.
        let slots = placed.map(\.frame) + [frames[.tileGap]].compactMap { $0 }
        guard let last = slots.max(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }) else { return .favorites(0) }
        if point.y >= last.maxY || (point.y >= last.minY && point.x >= last.maxX) { return .favorites(tiles.count) }
        if current?.favoritesGap != nil { return current }
        // Coming into the grid between tiles: by the nearest one.
        let nearest = placed.min { distance($0.frame, point) < distance($1.frame, point) }
        guard let nearest else { return .favorites(tiles.count) }
        return .favorites(point.x < nearest.frame.midX ? nearest.index : nearest.index + 1)
    }

    private func distance(_ frame: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(frame.midX - point.x, frame.midY - point.y)
    }

    // MARK: The pinned list

    private func pinnedTarget(over id: UUID, frame: CGRect, at point: CGPoint) -> SidebarDropTarget? {
        guard let place = space.location(of: id), let over = space.pinnedItem(id: id) else { return nil }
        if let folder = over.folder, point.y >= frame.minY + Self.folderLeadingEdge {
            return space.canPlace(item.pinnedItem, in: folder) ? .folder(folder.id) : nil
        }
        // The top edge of a folder, or a tab's top half: before it. A tab's bottom half: after it.
        let isBefore = over.folder != nil || point.y < frame.midY
        return pinnedTarget(in: place.parent, at: id, after: !isBefore)
    }

    private func pinnedTarget(in parent: PinnedFolder?, at id: UUID, after: Bool) -> SidebarDropTarget? {
        guard space.canPlace(item.pinnedItem, in: parent),
              let index = space.children(of: parent).filter({ $0.id != item.id }).firstIndex(where: { $0.id == id }) else { return nil }
        return .pinned(parent: parent?.id, index: after ? index + 1 : index)
    }

    /// The end of the pinned list, at its top level.
    private var pinnedEnd: SidebarDropTarget? {
        guard space.canPlace(item.pinnedItem, in: nil) else { return nil }
        return .pinned(parent: nil, index: space.pinnedItems.count { $0.id != item.id })
    }

    // MARK: The regular tabs

    private func regularTarget(over id: UUID, frame: CGRect, at point: CGPoint) -> SidebarDropTarget? {
        guard let index = space.tabs.filter({ $0.id != item.id }).firstIndex(where: { $0.id == id }) else { return nil }
        return regularTarget(at: point.y < frame.midY ? index : index + 1)
    }

    private func regularTarget(at index: Int) -> SidebarDropTarget? {
        item.tab == nil ? nil : .regular(index)
    }
}

// MARK: How the lists look meanwhile

/// A place in the favorites grid or the regular tabs while something is dragged: a tab, or the gap
/// the dragged one would drop into.
enum SidebarTabSlot: Identifiable {
    case tab(Tab)
    case gap(UUID)

    static let tileGapID = UUID()
    static let tabGapID = UUID()

    var id: UUID {
        switch self {
        case .tab(let tab): tab.id
        case .gap(let id): id
        }
    }

    /// `tabs` with the dragged item (`hidden`) left out, and a gap at `gap`.
    static func slots(_ tabs: [Tab], hiding hidden: SidebarDragItem?, gap: Int?, gapID: UUID) -> [SidebarTabSlot] {
        var slots = tabs.filter { hidden?.hides($0.id) != true }.map(SidebarTabSlot.tab)
        if let gap { slots.insert(.gap(gapID), at: min(max(gap, 0), slots.count)) }
        return slots
    }
}

// MARK: Dropping

extension BrowserStore {
    /// Where an item is now, as a drop target (dropping it there changes nothing), and the space it
    /// was picked up in: the one it is in, or for a favorite the one showing.
    func dropOrigin(of item: SidebarDragItem) -> (space: Space, target: SidebarDropTarget)? {
        if let tab = item.tab, let index = favorites.firstIndex(where: { $0.id == tab.id }) {
            return (activeSpace, .favorites(index))
        }
        guard let space = spaces.first(where: { $0.location(of: item.id) != nil || $0.tabs.contains { $0.id == item.id } }) else {
            return nil
        }
        if let index = space.tabs.firstIndex(where: { $0.id == item.id }) { return (space, .regular(index)) }
        guard let place = space.location(of: item.id) else { return nil }
        return (space, .pinned(parent: place.parent?.id, index: place.index))
    }

    /// Whether dropping there does anything: a tab dropped on a space's icon moves there, unless it
    /// is in that space already or is a favorite, which every space has. The lists only offer
    /// places the item may go.
    func canDrop(_ item: SidebarDragItem, on target: SidebarDropTarget) -> Bool {
        guard case .space(let id) = target else { return true }
        guard let tab = item.tab, !isFavorite(tab) else { return false }
        return space(containing: tab).map { $0.id != id } ?? false
    }

    /// Puts a dragged tab or folder where it was dropped, `space` being the one whose lists it was
    /// dropped in, with the moves the sidebar has always used. A tab from another space (carried
    /// over by holding it on that space's icon) moves to this one first, as dropping it on the icon
    /// would. False when nothing changed.
    @discardableResult
    func drop(_ item: SidebarDragItem, on target: SidebarDropTarget, in space: Space) -> Bool {
        guard canDrop(item, on: target) else { return false }
        switch (item, target) {
        case (.tab(let tab), .space(let id)):
            guard let destination = spaces.first(where: { $0.id == id }) else { return false }
            move(tab, to: destination)
            return true
        case (.tab(let tab), .favorites(let index)):
            moveTab(tab, pinned: true, to: index)
            return true
        case (.tab(let tab), .regular(let index)):
            guard let tab = bringing(tab, into: space) else { return false }
            moveTab(tab, pinned: false, to: index, in: space)
            return true
        case (_, .pinned), (_, .folder):
            return dropPinned(item, on: target, in: space)
        default:
            return false
        }
    }

    /// Into the pinned list. One folded away under the space's name opens, so the item doesn't
    /// vanish as it lands.
    private func dropPinned(_ item: SidebarDragItem, on target: SidebarDropTarget, in space: Space) -> Bool {
        let parent: PinnedFolder?
        let index: Int
        switch target {
        case .pinned(let parentID, let at):
            parent = parentID.flatMap(space.folder(id:))
            guard parentID == nil || parent != nil else { return false }
            index = at
        case .folder(let id):
            guard let folder = space.folder(id: id) else { return false }
            // Into a closed folder it goes last, and one already in there stays where it is.
            if folder.isCollapsed, space.location(of: item.id)?.parent?.id == id { return false }
            parent = folder
            index = folder.isCollapsed ? folder.children.count : 0
        default:
            return false
        }
        guard bringing(item, into: space), movePinnedItem(item.id, in: space, to: parent, at: index) else { return false }
        space.isPinnedListCollapsed = false
        return true
    }

    private func bringing(_ item: SidebarDragItem, into space: Space) -> Bool {
        guard let tab = item.tab else { return space.location(of: item.id) != nil }
        return bringing(tab, into: space) != nil
    }

    /// The tab, in `space`: one from another space moves there first (as a new tab with the
    /// space's profile, see `move(_:to:)`).
    private func bringing(_ tab: Tab, into space: Space) -> Tab? {
        guard !isFavorite(tab), let home = self.space(containing: tab), home.id != space.id else { return tab }
        move(tab, to: space)
        return space.tab(id: tab.id)
    }
}
