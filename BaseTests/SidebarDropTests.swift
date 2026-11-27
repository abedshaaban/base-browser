import Foundation
import Testing
@testable import Base

/// Dragging in the sidebar: where a held tab or folder would land for a pointer over the lists,
/// that the lists don't flicker as the gap moves, that letting go of it there does what the sidebar's
/// drops always did, and that sending it back changes nothing.
struct SidebarDropTests {
    // MARK: The grid

    @Test func theGridOpensWhereThePointerIsByHalvesOfTiles() throws {
        let sidebar = try Sidebar()
        let held = SidebarDragItem.tab(try sidebar.tab("r2"))
        let frames = sidebar.frames(holding: held, target: nil)
        let second = try #require(frames[.tile(try sidebar.tab("f2").id)])
        #expect(sidebar.target(held, at: CGPoint(x: second.minX + 5, y: second.midY), frames: frames) == .favorites(1))
        #expect(sidebar.target(held, at: CGPoint(x: second.maxX - 5, y: second.midY), frames: frames) == .favorites(2))
        // After the last tile, in its row or below it: the end.
        let last = try #require(frames[.tile(try sidebar.tab("f3").id)])
        #expect(sidebar.target(held, at: CGPoint(x: last.maxX + 20, y: last.midY), frames: frames) == .favorites(3))
        // The space's name is the end of the grid too.
        let header = try #require(frames[.header])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: header.midY), frames: frames) == .favorites(3))
    }

    @Test func aFavoriteMovesWithinTheGridCountingWithoutItself() throws {
        let sidebar = try Sidebar()
        let held = SidebarDragItem.tab(try sidebar.tab("f1"))
        // Picked up, its tile is the gap: over the gap nothing changes.
        let frames = sidebar.frames(holding: held, target: .favorites(0))
        let gap = try #require(frames[.tileGap])
        #expect(sidebar.target(held, at: CGPoint(x: gap.midX, y: gap.midY), current: .favorites(0), frames: frames) == .favorites(0))
        // The right half of f3, now the second tile: after it, at the end of [f2, f3].
        let third = try #require(frames[.tile(try sidebar.tab("f3").id)])
        #expect(sidebar.target(held, at: CGPoint(x: third.maxX - 4, y: third.midY), current: .favorites(0), frames: frames) == .favorites(2))
    }

    // MARK: The pinned list and its folders

    @Test func pinnedRowsAreBeforeOrAfterByHalvesAndFolderRowsAreInto() throws {
        let sidebar = try Sidebar()
        let held = SidebarDragItem.tab(try sidebar.tab("r1"))
        let frames = sidebar.frames(holding: held, target: nil)
        let p1 = try #require(frames[.row(try sidebar.tab("p1").id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: p1.minY + 4), frames: frames) == .pinned(parent: nil, index: 0))
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: p1.maxY - 4), frames: frames) == .pinned(parent: nil, index: 1))

        let folder = try #require(frames[.row(sidebar.folder.id)])
        // The top edge: before the folder; the rest: into it.
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: folder.minY + 3), frames: frames) == .pinned(parent: nil, index: 1))
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: folder.midY), frames: frames) == .folder(sidebar.folder.id))

        // Inside the folder: before or after its tabs.
        let p3 = try #require(frames[.row(try sidebar.tab("p3").id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: p3.maxY - 4), frames: frames) == .pinned(parent: sidebar.folder.id, index: 2))
    }

    @Test func foldersGoNoDeeperThanThreeAndNeverInsideThemselves() throws {
        let sidebar = try Sidebar()
        let space = sidebar.space
        let second = try #require(sidebar.store.newFolder(in: space, parent: sidebar.folder))
        let third = try #require(sidebar.store.newFolder(in: space, parent: second))
        let loose = try #require(sidebar.store.newFolder(in: space))
        let held = SidebarDragItem.folder(loose)
        let frames = sidebar.frames(holding: held, target: nil)

        // Into the second level is three deep: fine. Into the third would be four: no gap at all.
        let secondRow = try #require(frames[.row(second.id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: secondRow.midY), frames: frames) == .folder(second.id))
        let thirdRow = try #require(frames[.row(third.id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: thirdRow.midY), frames: frames) == nil)
        // Its top edge is before it, in the second level: three deep, fine.
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: thirdRow.minY + 2), frames: frames) == .pinned(parent: second.id, index: 0))

        // Held, the top folder's rows are gone; one left over from before it was picked up doesn't
        // let it go inside itself.
        let outer = SidebarDragItem.folder(sidebar.folder)
        let stale = sidebar.frames(holding: nil, target: nil)
        let inner = try #require(stale[.row(second.id)])
        let current = SidebarDropTarget.pinned(parent: nil, index: 1)
        #expect(sidebar.target(outer, at: CGPoint(x: 40, y: inner.midY), current: current, frames: stale) == current)
        #expect(!space.canPlace(.folder(sidebar.folder), in: second))

        // Folders stay in the pinned list: not the grid, not the regular tabs.
        let tile = try #require(frames[.tile(try sidebar.tab("f1").id)])
        #expect(sidebar.target(held, at: CGPoint(x: tile.midX, y: tile.midY), frames: frames) == nil)
        let regular = try #require(frames[.tab(try sidebar.tab("r2").id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: regular.midY), frames: frames) == nil)
    }

    // MARK: The divider and the regular tabs

    @Test func theDividerPinsAboveItsMiddleAndUnpinsBelow() throws {
        let sidebar = try Sidebar()
        let regular = SidebarDragItem.tab(try sidebar.tab("r2"))
        let frames = sidebar.frames(holding: regular, target: nil)
        let divider = try #require(frames[.divider])
        #expect(sidebar.target(regular, at: CGPoint(x: 40, y: divider.minY + 2), frames: frames) == .pinned(parent: nil, index: 3))
        #expect(sidebar.target(regular, at: CGPoint(x: 40, y: divider.maxY - 2), frames: frames) == .regular(0))
        let newTab = try #require(frames[.newTab])
        #expect(sidebar.target(regular, at: CGPoint(x: 40, y: newTab.midY), frames: frames) == .regular(0))

        let pinned = SidebarDragItem.tab(try sidebar.tab("p4"))
        let pinnedFrames = sidebar.frames(holding: pinned, target: nil)
        let line = try #require(pinnedFrames[.divider])
        #expect(sidebar.target(pinned, at: CGPoint(x: 40, y: line.maxY - 2), frames: pinnedFrames) == .regular(0))
    }

    @Test func regularRowsCountWithoutTheHeldTab() throws {
        let sidebar = try Sidebar()
        let held = SidebarDragItem.tab(try sidebar.tab("r3"))
        let frames = sidebar.frames(holding: held, target: .regular(2))
        let r2 = try #require(frames[.tab(try sidebar.tab("r2").id)])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: r2.minY + 4), current: .regular(2), frames: frames) == .regular(1))
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: r2.maxY - 4), current: .regular(2), frames: frames) == .regular(2))
        // Below the last row, and over the gap: the end, where it already is.
        let gap = try #require(frames[.tabGap])
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: gap.maxY + 50), current: .regular(2), frames: frames) == .regular(2))
        #expect(sidebar.target(held, at: CGPoint(x: 40, y: gap.midY), current: .regular(2), frames: frames) == .regular(2))
    }

    @Test func spaceIconsAndOutsideTheList() throws {
        let sidebar = try Sidebar()
        let work = sidebar.store.addSpace(name: "Work")
        let held = SidebarDragItem.tab(try sidebar.tab("r1"))
        let frames = sidebar.frames(holding: held, target: nil)
        let icon = CGRect(x: 40, y: 2100, width: 26, height: 26)
        let resolver = SidebarDropResolver(item: held, space: sidebar.space, favorites: sidebar.store.favorites, frames: frames, spaceIcons: [work.id: icon])
        #expect(resolver.target(at: CGPoint(x: icon.midX, y: icon.midY), current: .regular(0)) == .space(work.id))
        // Off the list (over the page, say): nowhere, so letting go sends it back.
        #expect(resolver.target(at: CGPoint(x: 400, y: 100), current: .regular(0)) == nil)
        let folder = SidebarDropResolver(item: .folder(sidebar.folder), space: sidebar.space, favorites: [], frames: frames, spaceIcons: [work.id: icon])
        #expect(folder.target(at: CGPoint(x: icon.midX, y: icon.midY), current: nil) == nil)
    }

    // MARK: No flicker

    /// Swept down the whole sidebar and back up, every time the gap moves and the rows are laid out
    /// again around it, the same pointer gives the same answer: the gap never moves back and forth.
    @Test(arguments: ["r2", "p1", "p2", "f2"])
    func theGapStaysPutOnceItMoves(_ name: String) throws {
        let sidebar = try Sidebar()
        let held = SidebarDragItem.tab(try sidebar.tab(name))
        var target = sidebar.store.dropOrigin(of: held)?.target
        var zones: [SidebarDropTarget.Zone] = []
        let ys = Array(stride(from: 0, through: 700, by: 3)) + Array(stride(from: 700, through: 0, by: -3))
        for y in ys {
            let point = CGPoint(x: 60, y: CGFloat(y))
            target = sidebar.target(held, at: point, current: target, frames: sidebar.frames(holding: held, target: target))
            let again = sidebar.target(held, at: point, current: target, frames: sidebar.frames(holding: held, target: target))
            #expect(again == target, "at y = \(y)")
            if let zone = target?.zone, zones.last != zone { zones.append(zone) }
        }
        // It went through every part of the sidebar, down and back up.
        #expect(zones.contains(.grid) && zones.contains(.pinned) && zones.contains(.folder(sidebar.folder.id)) && zones.contains(.regular))
        #expect(zones.first == .grid || zones.first == sidebar.store.dropOrigin(of: held)?.target.zone)
    }

    // MARK: Dropping

    /// Each drop does what the sidebar's drop code did before: the same store calls.
    @Test func droppingMakesTheMovesTheSidebarAlwaysMade() throws {
        func compare(_ drop: (Sidebar) throws -> Void, _ before: (Sidebar) throws -> Void) throws {
            let new = try Sidebar(), old = try Sidebar()
            try drop(new)
            try before(old)
            #expect(new.layout == old.layout)
            #expect(new.space.isPinnedListCollapsed == old.space.isPinnedListCollapsed)
        }
        // Into the grid.
        try compare({ $0.store.drop(.tab(try $0.tab("r1")), on: .favorites(1), in: $0.space) },
                    { $0.store.moveTab(try $0.tab("r1"), pinned: true, to: 1) })
        // Above the divider, into a list folded away: it opens.
        try compare({ sidebar in
            sidebar.space.isPinnedListCollapsed = true
            sidebar.store.drop(.tab(try sidebar.tab("r2")), on: .pinned(parent: nil, index: 3), in: sidebar.space)
        }, { sidebar in
            sidebar.space.isPinnedListCollapsed = true
            sidebar.store.togglePinnedListCollapsed(in: sidebar.space)
            sidebar.store.movePinnedItem(try sidebar.tab("r2").id, in: sidebar.space, to: nil, at: sidebar.space.pinnedItems.count)
        })
        // Below the divider: unpinned, at the top of the regular tabs.
        try compare({ $0.store.drop(.tab(try $0.tab("p2")), on: .regular(0), in: $0.space) },
                    { $0.store.moveTab(try $0.tab("p2"), pinned: false, to: 0, in: $0.space) })
        // Into a closed folder: at its end. Into an open one: first.
        try compare({ sidebar in
            sidebar.folder.isCollapsed = true
            sidebar.store.drop(.tab(try sidebar.tab("p1")), on: .folder(sidebar.folder.id), in: sidebar.space)
        }, { sidebar in
            sidebar.folder.isCollapsed = true
            sidebar.store.movePinnedItem(try sidebar.tab("p1").id, in: sidebar.space, to: sidebar.folder, at: sidebar.folder.children.count)
        })
        try compare({ $0.store.drop(.tab(try $0.tab("r3")), on: .folder($0.folder.id), in: $0.space) },
                    { $0.store.movePinnedItem(try $0.tab("r3").id, in: $0.space, to: $0.folder, at: 0) })
        // Just above the folder, from above it (index counted without itself) and from below.
        try compare({ $0.store.drop(.tab(try $0.tab("p1")), on: .pinned(parent: nil, index: 0), in: $0.space) }, { _ in })
        try compare({ $0.store.drop(.tab(try $0.tab("p4")), on: .pinned(parent: nil, index: 1), in: $0.space) },
                    { $0.store.movePinnedItem(try $0.tab("p4").id, in: $0.space, to: nil, at: 1) })
        // Reordering the regular tabs.
        try compare({ $0.store.drop(.tab(try $0.tab("r1")), on: .regular(2), in: $0.space) },
                    { $0.store.moveTab(try $0.tab("r1"), pinned: false, to: 2, in: $0.space) })
    }

    @Test func droppingOnASpaceIconMovesTheTabThereAndAFolderIntoItselfDoesNothing() throws {
        let sidebar = try Sidebar()
        let work = sidebar.store.addSpace(name: "Work")
        let tab = try sidebar.tab("r1")
        #expect(sidebar.store.drop(.tab(tab), on: .space(work.id), in: sidebar.space))
        #expect(work.tabs.map(\.id) == [tab.id])
        #expect(!sidebar.space.tabs.contains { $0.id == tab.id })
        // Not onto its own space, and not a favorite, which every space has.
        #expect(!sidebar.store.drop(.tab(try sidebar.tab("r2")), on: .space(sidebar.space.id), in: sidebar.space))
        #expect(!sidebar.store.drop(.tab(try sidebar.tab("f1")), on: .space(work.id), in: sidebar.space))

        let inner = try #require(sidebar.store.newFolder(in: sidebar.space, parent: sidebar.folder))
        let before = sidebar.layout
        #expect(!sidebar.store.drop(.folder(sidebar.folder), on: .folder(inner.id), in: sidebar.space))
        #expect(sidebar.layout == before)
    }

    /// Held on another space's icon, that space opens and the tab can be dropped into its lists.
    @Test func aTabCarriedIntoAnotherSpaceMovesThere() throws {
        let sidebar = try Sidebar()
        let work = sidebar.store.addSpace(name: "Work", profileID: sidebar.store.addProfile(name: "Work").id)
        let folder = try #require(sidebar.store.newFolder(in: work))
        let tab = try sidebar.tab("r2")
        #expect(sidebar.store.drop(.tab(tab), on: .pinned(parent: folder.id, index: 0), in: work))
        let moved = try #require(folder.children.first?.tab)
        #expect(moved.id == tab.id)
        #expect(moved.profileID == work.profileID)
        #expect(moved.pinnedPage?.url.absoluteString == "https://r2.test/")
        #expect(sidebar.layout == "f1 f2 f3 | p1 [p2 p3] p4 | r1 r3")
    }

    /// The gap is exactly where the item ends up: when the real row takes its copy's place,
    /// nothing in the list moves.
    @Test func theRowLandsWhereTheGapWas() throws {
        let cases: [(String, SidebarDropTarget)] = [
            ("r1", .favorites(0)), ("f2", .favorites(3)), ("p1", .pinned(parent: nil, index: 2)),
            ("r2", .pinned(parent: nil, index: 0)), ("p4", .regular(1)), ("r3", .regular(0)),
        ]
        for (name, target) in cases {
            let sidebar = try Sidebar()
            let tab = try sidebar.tab(name)
            let held = SidebarDragItem.tab(tab)
            func shown(_ ids: [UUID], gap: UUID) -> [UUID] { ids.map { $0 == gap ? tab.id : $0 } }
            let tiles = shown(SidebarTabSlot.slots(sidebar.store.favorites, hiding: held, gap: target.favoritesGap, gapID: SidebarTabSlot.tileGapID).map(\.id),
                              gap: SidebarTabSlot.tileGapID)
            let rows = shown(PinnedRow.rows(in: sidebar.space, hiding: held, gap: target.pinnedGap(in: sidebar.space)).map(\.id), gap: PinnedRow.gapID)
            let tabs = shown(SidebarTabSlot.slots(sidebar.space.tabs, hiding: held, gap: target.regularGap, gapID: SidebarTabSlot.tabGapID).map(\.id),
                             gap: SidebarTabSlot.tabGapID)
            #expect(sidebar.store.drop(held, on: target, in: sidebar.space))
            #expect(sidebar.store.favorites.map(\.id) == tiles, "\(name)")
            #expect(PinnedRow.rows(in: sidebar.space).map(\.id) == rows, "\(name)")
            #expect(sidebar.space.tabs.map(\.id) == tabs, "\(name)")
        }
    }

    // MARK: Sending it back

    /// Picked up, held on a closed folder until it springs open, then sent back with Escape: the
    /// store is as it was, the folder closed again.
    @Test func cancellingLeavesEverythingAsItWas() async throws {
        let sidebar = try Sidebar()
        sidebar.folder.isCollapsed = true
        let drag = SidebarDrag()
        drag.store = sidebar.store
        let frames = sidebar.frames(holding: nil, target: nil)
        sidebar.report(frames, to: drag)
        let before = sidebar.layout
        let r2 = try #require(frames[.tab(try sidebar.tab("r2").id)])
        let folder = try #require(frames[.row(sidebar.folder.id)])

        drag.press(at: CGPoint(x: 40, y: r2.midY), excluding: nil)
        #expect(!drag.dragged(to: CGPoint(x: 41, y: r2.midY + 1)))
        #expect(drag.dragged(to: CGPoint(x: 40, y: folder.midY)))
        #expect(drag.target == .folder(sidebar.folder.id))
        try await Task.sleep(for: .milliseconds(700))
        #expect(!sidebar.folder.isCollapsed)

        #expect(drag.cancel())
        #expect(drag.target == .regular(1))
        #expect(sidebar.folder.isCollapsed)
        #expect(sidebar.layout == before)
    }

    @Test func aPressThatDoesntMoveIsAClick() throws {
        let sidebar = try Sidebar()
        let drag = SidebarDrag()
        drag.store = sidebar.store
        let frames = sidebar.frames(holding: nil, target: nil)
        sidebar.report(frames, to: drag)
        let r1 = try #require(frames[.tab(try sidebar.tab("r1").id)])
        drag.press(at: CGPoint(x: 40, y: r1.midY), excluding: nil)
        #expect(!drag.dragged(to: CGPoint(x: 42, y: r1.midY + 2)))
        #expect(!drag.released())
        #expect(!drag.isActive)
    }

    /// The favorites stay put above the spaces' pages, so their frames, reported once, still hold
    /// in the space that comes in under them: a tab carried into another space goes into the grid
    /// there, and a tile pressed there picks its favorite up.
    @Test func theGridsFramesHoldAfterTheSpaceChanges() throws {
        let sidebar = try Sidebar()
        let home = sidebar.space
        let work = sidebar.store.addSpace(name: "Work")
        sidebar.store.selectSpace(home)
        let drag = SidebarDrag()
        drag.store = sidebar.store
        let frames = sidebar.frames(holding: nil, target: nil)
        sidebar.report(frames, to: drag)
        let list = try #require(frames[.list])
        // The new space's page slides in under the grid, where the first one's was.
        drag.setFrame(list, for: .list, in: work.id)
        drag.setFrame(CGRect(x: 8, y: list.minY, width: 224, height: 24), for: .header, in: work.id)
        let r2 = try #require(frames[.tab(try sidebar.tab("r2").id)])
        let f2 = try #require(frames[.tile(try sidebar.tab("f2").id)])

        drag.press(at: CGPoint(x: 40, y: r2.midY), excluding: nil)
        #expect(drag.dragged(to: CGPoint(x: 40, y: r2.midY + 20)))
        sidebar.store.selectSpace(work)
        #expect(drag.dragged(to: CGPoint(x: f2.minX + 5, y: f2.midY)))
        #expect(drag.target == .favorites(1))
        #expect(drag.cancel())
        #expect(sidebar.store.activeSpaceID == home.id)

        // Fresh, with the frames the sidebar has after switching: the grid's from before.
        let next = SidebarDrag()
        next.store = sidebar.store
        sidebar.report(frames, to: next)
        next.setFrame(list, for: .list, in: work.id)
        sidebar.store.selectSpace(work)
        next.press(at: CGPoint(x: f2.midX, y: f2.midY), excluding: nil)
        #expect(next.dragged(to: CGPoint(x: f2.midX, y: f2.midY + 8)))
        #expect(next.item?.id == (try sidebar.tab("f2")).id)
        #expect(next.target == .favorites(1))
        #expect(next.cancel())
    }

    /// Over the grid, a press is on its tiles only: a row scrolled up out of sight under it, which
    /// still has a frame there, isn't picked up.
    @Test func aPressOverTheGridNeverPicksUpARowUnderIt() throws {
        let sidebar = try Sidebar()
        let drag = SidebarDrag()
        drag.store = sidebar.store
        let frames = sidebar.frames(holding: nil, target: nil)
        sidebar.report(frames, to: drag)
        let grid = try #require(frames[.grid])
        let r1 = try sidebar.tab("r1")
        drag.setFrame(CGRect(x: 8, y: grid.maxY - 30, width: 224, height: 34), for: .tab(r1.id), in: sidebar.space.id)
        // Between the tiles' rows, over the hidden row.
        drag.press(at: CGPoint(x: 200, y: grid.maxY - 4), excluding: nil)
        #expect(!drag.dragged(to: CGPoint(x: 200, y: grid.maxY + 20)))
        #expect(!drag.isActive)
    }

    /// Moving a favorite within the grid keeps it showing where it was selected.
    @Test func reorderingASelectedFavoriteKeepsItShowing() throws {
        let sidebar = try Sidebar()
        let favorite = try sidebar.tab("f1")
        sidebar.store.select(favorite)
        #expect(sidebar.store.drop(.tab(favorite), on: .favorites(2), in: sidebar.space))
        #expect(sidebar.space.selectedTabID == favorite.id)
        #expect(sidebar.layout.hasPrefix("f2 f3 f1 |"))
    }
}

/// A space with three favorites, a pinned list with a folder, and three regular tabs:
/// `f1 f2 f3 | p1 [p2 p3] p4 | r1 r2 r3`. Each tab is named by its host.
private struct Sidebar {
    let store: BrowserStore
    let space: Space
    let folder: PinnedFolder

    init() throws {
        store = TestSupport.makeStore()
        space = store.activeSpace
        // Each new tab goes on top, so the last opened is first.
        let names = ["r3", "r2", "r1", "p4", "p3", "p2", "p1", "f3", "f2", "f1"]
        let tabs = try TestSupport.openTabs(names.map { "https://\($0).test/" }, in: store)
        let byName = Dictionary(uniqueKeysWithValues: zip(names, tabs))
        func tab(_ name: String) throws -> Tab { try #require(byName[name]) }
        for name in ["f1", "f2", "f3"] { store.pinToTop(try tab(name)) }
        store.pinToSpace(try tab("p1"))
        folder = try #require(store.newFolder(in: space))
        store.pinToSpace(try tab("p2"), in: folder)
        store.pinToSpace(try tab("p3"), in: folder)
        store.pinToSpace(try tab("p4"))
        store.select(try tab("r1"))
    }

    func tab(_ name: String) throws -> Tab {
        try #require(store.allTabs.first { $0.url?.host() == "\(name).test" })
    }

    /// The sidebar's three places, top to bottom, folders in brackets.
    var layout: String {
        func name(_ tab: Tab) -> String { tab.url?.host()?.replacingOccurrences(of: ".test", with: "") ?? "?" }
        func describe(_ items: [PinnedItem]) -> String {
            items.map { item in
                switch item {
                case .tab(let tab): name(tab)
                case .folder(let folder): "[" + describe(folder.children) + "]"
                }
            }.joined(separator: " ")
        }
        return [store.favorites.map(name).joined(separator: " "), describe(space.pinnedItems), space.tabs.map(name).joined(separator: " ")]
            .joined(separator: " | ")
    }

    func target(_ item: SidebarDragItem, at point: CGPoint, current: SidebarDropTarget? = nil, frames: [SidebarSlot: CGRect]) -> SidebarDropTarget? {
        SidebarDropResolver(item: item, space: space, favorites: store.favorites, frames: frames).target(at: point, current: current)
    }

    /// The frames the sidebar lays its parts out in, with `held` left out and the gap at `target`:
    /// the favorites grid (`SidebarFavoritesGrid`), tiles 48 wide and 4 to a row, then under it the
    /// space's list (`SpaceTabList`), rows 34 high and 2 apart.
    func frames(holding held: SidebarDragItem?, target: SidebarDropTarget?) -> [SidebarSlot: CGRect] {
        var frames: [SidebarSlot: CGRect] = [:]
        var y: CGFloat = 0
        func row(_ slot: SidebarSlot, height: CGFloat = SidebarDrag.rowHeight) {
            frames[slot] = CGRect(x: 8, y: y, width: 224, height: height)
            y += height + 2
        }
        let tiles = SidebarFavorites.slots(store.favorites, hiding: held, gap: target?.favoritesGap, isFavorite: store.isFavorite)
        if let tiles {
            for (index, tile) in tiles.enumerated() {
                let frame = CGRect(x: 8 + CGFloat(index % 4) * 54, y: 4 + CGFloat(index / 4) * 48, width: 48, height: 42)
                if case .tab(let tab) = tile { frames[.tile(tab.id)] = frame } else { frames[.tileGap] = frame }
            }
            let height = 4 + CGFloat(max((tiles.count + 3) / 4, 1)) * 48 + 6
            frames[.grid] = CGRect(x: 0, y: 0, width: 240, height: height)
            y = height
        }
        frames[.list] = CGRect(x: 0, y: y, width: 240, height: 2000)
        row(.header, height: 24)
        for pinned in PinnedRow.rows(in: space, hiding: held, gap: target?.pinnedGap(in: space)) {
            row(pinned.item == nil ? .rowGap : .row(pinned.id))
        }
        row(.divider, height: 20)
        row(.newTab)
        for slot in SidebarTabSlot.slots(space.tabs, hiding: held, gap: target?.regularGap, gapID: SidebarTabSlot.tabGapID) {
            if case .tab(let tab) = slot { row(.tab(tab.id)) } else { row(.tabGap) }
        }
        return frames
    }

    /// Reports `frames` as the sidebar's views do: the grid's apart from any space, the rest as `space`'s.
    func report(_ frames: [SidebarSlot: CGRect], to drag: SidebarDrag, as space: Space? = nil) {
        for (slot, frame) in frames {
            switch slot {
            case .grid, .tile, .tileGap: drag.setFrame(frame, for: slot, in: SidebarDrag.favoritesID)
            default: drag.setFrame(frame, for: slot, in: (space ?? self.space).id)
            }
        }
    }
}
