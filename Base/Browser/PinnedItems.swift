import Foundation
import Observation

/// A folder in a space's pinned list. Folders only live there, and nest at most `maximumDepth` deep.
@Observable
final class PinnedFolder: Identifiable {
    /// A folder inside a folder inside a folder, and no deeper: past that the sidebar runs out of room
    /// for names, and a tree that deep is easier to lose things in than to find them.
    static let maximumDepth = 3
    static let defaultName = "New Folder"

    let id: UUID
    var name: String
    var isCollapsed: Bool
    var children: [PinnedItem]

    init(id: UUID = UUID(), name: String = PinnedFolder.defaultName, isCollapsed: Bool = false, children: [PinnedItem] = []) {
        self.id = id
        self.name = name
        self.isCollapsed = isCollapsed
        self.children = children
    }

    /// Levels of folders from this one down: 1 for a folder with no folders in it.
    var height: Int {
        1 + (children.compactMap(\.folder).map(\.height).max() ?? 0)
    }

    /// Every tab inside, at any depth, in sidebar order.
    var allTabs: [Tab] {
        children.flatMap { item -> [Tab] in
            switch item {
            case .tab(let tab): [tab]
            case .folder(let folder): folder.allTabs
            }
        }
    }

    /// True for this folder and every folder inside it.
    func encloses(_ id: UUID) -> Bool {
        self.id == id || children.contains { $0.folder?.encloses(id) ?? false }
    }

    /// See `Tab.record(in:)`.
    func record(in spaceProfileID: UUID) -> PinnedFolderRecord {
        PinnedFolderRecord(id: id, name: name, isCollapsed: isCollapsed, children: children.map { $0.record(in: spaceProfileID) })
    }
}

/// One entry of a space's pinned list.
enum PinnedItem: Identifiable {
    case tab(Tab)
    case folder(PinnedFolder)

    var id: UUID {
        switch self {
        case .tab(let tab): tab.id
        case .folder(let folder): folder.id
        }
    }

    var tab: Tab? { if case .tab(let tab) = self { tab } else { nil } }
    var folder: PinnedFolder? { if case .folder(let folder) = self { folder } else { nil } }

    /// See `Tab.record(in:)`.
    func record(in spaceProfileID: UUID) -> PinnedItemRecord {
        switch self {
        case .tab(let tab): .tab(tab.record(in: spaceProfileID))
        case .folder(let folder): .folder(folder.record(in: spaceProfileID))
        }
    }
}

/// Where a tab sits in the sidebar.
enum TabSection {
    /// The favorites grid at the top of every space ("Pin to Top"). See `BrowserStore.section(of:)`.
    case top
    /// The space's pinned list, possibly in a folder ("Pin to Space").
    case space
    /// The regular tabs below "New Tab", which get archived when left alone.
    case unpinned
}

/// Where an entry sits in the pinned list: in a folder (nil for the top level), at an index.
struct PinnedLocation: Equatable {
    var parent: PinnedFolder?
    var index: Int

    static func == (lhs: PinnedLocation, rhs: PinnedLocation) -> Bool {
        lhs.parent?.id == rhs.parent?.id && lhs.index == rhs.index
    }
}

/// A folder as menus list it: with the names of the folders it is in, so two folders of the same
/// name can be told apart.
struct PinnedFolderEntry: Identifiable {
    let folder: PinnedFolder
    let path: [String]

    var id: UUID { folder.id }
    var depth: Int { path.count }
    var title: String { path.joined(separator: " › ") }
}

// MARK: The pinned list

extension Space {
    /// The tabs in the pinned list, at any depth, in sidebar order.
    var pinnedListTabs: [Tab] {
        pinnedItems.flatMap { item -> [Tab] in
            switch item {
            case .tab(let tab): [tab]
            case .folder(let folder): folder.allTabs
            }
        }
    }

    /// Where one of the space's own tabs is. Nil for any other tab, favorites included.
    func section(of tab: Tab) -> TabSection? {
        if tabs.contains(where: { $0.id == tab.id }) { return .unpinned }
        return location(of: tab.id) == nil ? nil : .space
    }

    func isPinnedToSpace(_ tab: Tab) -> Bool { location(of: tab.id) != nil }

    /// Finds a tab in the pinned list without building `pinnedListTabs`.
    func pinnedListTab(id: UUID) -> Tab? {
        func find(in items: [PinnedItem]) -> Tab? {
            for item in items {
                switch item {
                case .tab(let tab) where tab.id == id: return tab
                case .folder(let folder): if let tab = find(in: folder.children) { return tab }
                default: continue
                }
            }
            return nil
        }
        return find(in: pinnedItems)
    }

    func location(of id: UUID) -> PinnedLocation? {
        func find(in items: [PinnedItem], parent: PinnedFolder?) -> PinnedLocation? {
            for (index, item) in items.enumerated() {
                if item.id == id { return PinnedLocation(parent: parent, index: index) }
                if let folder = item.folder, let found = find(in: folder.children, parent: folder) { return found }
            }
            return nil
        }
        return find(in: pinnedItems, parent: nil)
    }

    func pinnedItem(id: UUID) -> PinnedItem? {
        guard let location = location(of: id) else { return nil }
        return children(of: location.parent)[location.index]
    }

    func folder(id: UUID) -> PinnedFolder? { pinnedItem(id: id)?.folder }

    /// 1 for a folder at the top of the list, 0 for the list itself (`nil`).
    func depth(of folder: PinnedFolder?) -> Int {
        guard let folder, let location = location(of: folder.id) else { return 0 }
        return depth(of: location.parent) + 1
    }

    /// Every folder in sidebar order, for menus that list where things can go.
    var allFolders: [PinnedFolderEntry] {
        func walk(_ items: [PinnedItem], path: [String]) -> [PinnedFolderEntry] {
            items.compactMap(\.folder).flatMap { folder in
                let path = path + [folder.name]
                return [PinnedFolderEntry(folder: folder, path: path)] + walk(folder.children, path: path)
            }
        }
        return walk(pinnedItems, path: [])
    }

    func children(of parent: PinnedFolder?) -> [PinnedItem] {
        parent?.children ?? pinnedItems
    }

    /// Whether `item` may go into `parent` (nil: the top of the list). A tab can go anywhere; a folder
    /// can't go inside itself, and can't take what it holds past `PinnedFolder.maximumDepth`.
    func canPlace(_ item: PinnedItem, in parent: PinnedFolder?) -> Bool {
        if let parent, location(of: parent.id) == nil { return false }
        guard let folder = item.folder else { return true }
        if let parent, folder.encloses(parent.id) { return false }
        return depth(of: parent) + folder.height <= PinnedFolder.maximumDepth
    }

    /// Whether a new folder fits inside `parent`.
    func canAddFolder(in parent: PinnedFolder?) -> Bool {
        depth(of: parent) < PinnedFolder.maximumDepth
    }

    /// Takes an entry out of the pinned list, wherever it is.
    @discardableResult
    func removePinnedItem(id: UUID) -> PinnedItem? {
        guard let location = location(of: id) else { return nil }
        return editChildren(of: location.parent) { $0.remove(at: location.index) }
    }

    /// Puts an entry into `parent` at `index` (clamped). The caller has checked `canPlace`.
    func insertPinnedItem(_ item: PinnedItem, in parent: PinnedFolder?, at index: Int) {
        editChildren(of: parent) { $0.insert(item, at: min(max(index, 0), $0.count)) }
    }

    @discardableResult
    func editChildren<Result>(of parent: PinnedFolder?, _ edit: (inout [PinnedItem]) -> Result) -> Result {
        if let parent { return edit(&parent.children) }
        return edit(&pinnedItems)
    }

    /// Takes a tab out of whichever part of the space holds it. False when the space doesn't have it.
    @discardableResult
    func detach(_ tab: Tab) -> Bool {
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs.remove(at: index)
        } else if removePinnedItem(id: tab.id) == nil {
            return false
        }
        return true
    }

    /// Swaps every tab in the space, folders included, for what `transform` returns. Order, folders
    /// and selection are kept.
    func replaceTabs(_ transform: (Tab) -> Tab) {
        func replace(_ items: [PinnedItem]) -> [PinnedItem] {
            items.map { item in
                switch item {
                case .tab(let tab):
                    return .tab(transform(tab))
                case .folder(let folder):
                    folder.children = replace(folder.children)
                    return item
                }
            }
        }
        pinnedItems = replace(pinnedItems)
        tabs = tabs.map(transform)
    }
}
