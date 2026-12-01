import Foundation
import Testing
@testable import Base

/// The three places a tab can sit in its space (the favorites grid, the pinned list, the regular
/// tabs), the pinned list's folders, and the pinned page pinned tabs go back to.
struct PinningTests {
    // MARK: Between the three places

    @Test func tabsMoveBetweenTopSpaceAndUnpinned() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        let a = tabs[0]
        a.title = "A"

        store.pinToSpace(a)
        #expect(space.section(of: a) == .space)
        #expect(space.pinnedListURLs == ["https://a.test/"])
        #expect(space.tabURLs == ["https://c.test/", "https://b.test/"])
        #expect(a.pinnedPage == PinnedPage(url: try TestSupport.url("https://a.test/"), title: "A"))

        store.pinToTop(a)
        #expect(store.section(of: a) == .top)
        #expect(space.section(of: a) == nil)
        #expect(space.pinnedItems.isEmpty)
        #expect(a.pinnedPage == nil)

        store.pinToSpace(a)
        #expect(store.favorites.isEmpty)
        #expect(space.section(of: a) == .space)

        store.unpin(a)
        #expect(space.section(of: a) == .unpinned)
        #expect(space.tabs.first?.id == a.id)
        #expect(a.pinnedPage == nil)
        #expect(space.allTabs.count == 3)
    }

    /// The Pin / Unpin shortcut (⌘D) pins to the space, as in Arc, and unpins from either place.
    @Test func togglePinUnpinsFromEitherPlace() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.togglePin(tabs[1])
        #expect(store.section(of: tabs[1]) == .space)
        store.pinToTop(tabs[0])
        store.togglePin(tabs[1])
        #expect(store.section(of: tabs[1]) == .unpinned)
        store.togglePin(tabs[0])
        #expect(store.section(of: tabs[0]) == .unpinned)
        #expect(space.tabs.count == 2)
    }

    @Test func draggingMovesTabsBetweenAllThreePlaces() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        let folder = try #require(store.newFolder(in: space))

        // From the regular tabs and from the grid straight into a folder.
        #expect(store.movePinnedItem(tabs[0].id, in: space, to: folder, at: 0))
        store.pinToTop(tabs[1])
        #expect(store.movePinnedItem(tabs[1].id, in: space, to: folder, at: 0))
        #expect(folder.children.map(\.id) == [tabs[1].id, tabs[0].id])
        #expect(tabs[1].pinnedPage?.url.absoluteString == "https://b.test/")

        // Out of the folder to the top level, ahead of the folder.
        #expect(store.movePinnedItem(tabs[0].id, in: space, to: nil, at: 0))
        #expect(space.pinnedItems.map(\.id) == [tabs[0].id, folder.id])

        // From the pinned list to the grid and the regular tabs.
        store.moveTab(tabs[0], pinned: true, to: 0)
        #expect(store.favorites.map(\.id) == [tabs[0].id])
        #expect(tabs[0].pinnedPage == nil)
        store.moveTab(tabs[1], pinned: false, to: 1)
        #expect(space.tabs.map(\.id) == [tabs[2].id, tabs[1].id])
        #expect(folder.children.isEmpty)
        #expect(store.tabs(in: space).count == 3)
    }

    // MARK: Folders

    @Test func foldersAreCreatedRenamedAndCollapsed() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.pinToSpace(tabs[0])
        store.pinToSpace(tabs[1])

        // "Move to New Folder": the folder takes the tab's place, with the tab in it.
        let folder = try #require(store.moveToNewFolder(tabs[1]))
        #expect(folder.name == PinnedFolder.defaultName)
        #expect(space.pinnedItems.map(\.id) == [tabs[0].id, folder.id])
        #expect(folder.children.map(\.id) == [tabs[1].id])

        store.renameFolder(folder, to: "  Work  ")
        #expect(folder.name == "Work")
        store.renameFolder(folder, to: "   ")
        #expect(folder.name == "Work")

        store.toggleCollapsed(folder)
        #expect(folder.isCollapsed)
        // A closed folder hides its tabs, except the one showing.
        store.select(tabs[0])
        #expect(PinnedRow.rows(in: space).map(\.id) == [tabs[0].id, folder.id])
        store.select(tabs[1])
        #expect(PinnedRow.rows(in: space).map(\.id) == [tabs[0].id, folder.id, tabs[1].id])
        #expect(PinnedRow.rows(in: space).map(\.depth) == [0, 0, 1])
    }

    @Test func deletingAFolderCanMoveItsContentsUp() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        store.pinToSpace(tabs[0])
        let outer = try #require(store.newFolder(in: space))
        let inner = try #require(store.newFolder(in: space, parent: outer))
        store.pinToSpace(tabs[1], in: outer)
        store.pinToSpace(tabs[2], in: inner)
        #expect(space.pinnedItems.map(\.id) == [tabs[0].id, outer.id])
        #expect(outer.children.map(\.id) == [inner.id, tabs[1].id])

        store.deleteFolder(outer, in: space, closingTabs: false)
        #expect(space.pinnedItems.map(\.id) == [tabs[0].id, inner.id, tabs[1].id])
        #expect(inner.children.map(\.id) == [tabs[2].id])
        #expect(space.allTabs.count == 3)
        #expect(store.recentlyClosed.isEmpty)
    }

    @Test func deletingAFolderCanCloseItsTabs() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        let folder = try #require(store.newFolder(in: space))
        let inner = try #require(store.newFolder(in: space, parent: folder))
        store.pinToSpace(tabs[1], in: folder)
        store.pinToSpace(tabs[2], in: inner)
        store.select(tabs[2])

        store.deleteFolder(folder, in: space, closingTabs: true)
        #expect(space.pinnedItems.isEmpty)
        #expect(space.allTabs.map(\.id) == [tabs[0].id])
        #expect(Set(store.recentlyClosed.compactMap(\.url?.absoluteString)) == ["https://b.test/", "https://c.test/"])
        // The tab that was showing went with the folder; what is left takes its place.
        #expect(space.selectedTabID == tabs[0].id)
    }

    @Test func foldersNestThreeDeepAndNoDeeper() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tab = store.openTab(url: try TestSupport.url("https://a.test/"))
        let first = try #require(store.newFolder(in: space))
        let second = try #require(store.newFolder(in: space, parent: first))
        let third = try #require(store.newFolder(in: space, parent: second))
        #expect(space.depth(of: third) == 3)
        #expect(!space.canAddFolder(in: third))
        #expect(store.newFolder(in: space, parent: third) == nil)
        #expect(third.children.isEmpty)

        // A tab can go in the deepest folder, but can't get a folder of its own there.
        store.pinToSpace(tab, in: third)
        #expect(third.children.map(\.id) == [tab.id])
        #expect(!store.canMoveToNewFolder(tab))
        #expect(store.moveToNewFolder(tab) == nil)

        // A folder holding a folder is two deep: it fits at the top or in a top-level folder, no deeper.
        let pair = try #require(store.newFolder(in: space))
        _ = try #require(store.newFolder(in: space, parent: pair))
        #expect(!store.movePinnedItem(pair.id, in: space, to: second, at: 0))
        #expect(space.location(of: pair.id) == PinnedLocation(parent: nil, index: 1))
        #expect(store.movePinnedItem(pair.id, in: space, to: first, at: 0))
        #expect(space.depth(of: pair) == 2)
    }

    @Test func aFolderNeverGoesInsideItself() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let outer = try #require(store.newFolder(in: space))
        let inner = try #require(store.newFolder(in: space, parent: outer))
        #expect(!store.movePinnedItem(outer.id, in: space, to: outer, at: 0))
        #expect(!store.movePinnedItem(outer.id, in: space, to: inner, at: 0))
        #expect(space.pinnedItems.map(\.id) == [outer.id])
        #expect(outer.children.map(\.id) == [inner.id])
        // The other way round is fine.
        #expect(store.movePinnedItem(inner.id, in: space, to: nil, at: 0))
        #expect(store.movePinnedItem(outer.id, in: space, to: inner, at: 0))
        #expect(space.pinnedItems.map(\.id) == [inner.id])
    }

    // MARK: Pinned page

    @Test func closingAPinnedTabPutsItsPageAwayAndKeepsTheRow() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let regular = store.openTab(url: try TestSupport.url("https://regular.test/"))
        let pinned = store.openTab(url: try TestSupport.url("https://pinned.test/"))
        pinned.title = "Pinned"
        store.pinToSpace(pinned)
        #expect(!pinned.hasLeftPinnedPage)

        // The tab browses somewhere else.
        pinned.url = try TestSupport.url("https://pinned.test/elsewhere")
        pinned.title = "Elsewhere"
        #expect(pinned.hasLeftPinnedPage)

        // ⌘W (and the × on its row) leaves it pinned, back at its pinned page.
        store.closeSelectedTab()
        #expect(space.pinnedListTabs.map(\.id) == [pinned.id])
        #expect(pinned.isSuspended)
        #expect(pinned.url?.absoluteString == "https://pinned.test/")
        #expect(pinned.title == "Pinned")
        #expect(!pinned.hasLeftPinnedPage)
        #expect(!pinned.canGoBack)
        #expect(store.selectedTab?.id == regular.id)
        #expect(store.recentlyClosed.isEmpty)

        // Close Tab in its menu (and Unpin) are how it goes for good.
        store.close(pinned)
        #expect(space.pinnedItems.isEmpty)
        #expect(store.recentlyClosed.first?.url?.absoluteString == "https://pinned.test/")
    }

    @Test func closingTheLastRegularTabDoesNotReopenAPinnedTabThatWasPutAway() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let live = store.openTab(url: try TestSupport.url("https://live.test/"))
        store.pinToSpace(live)
        TestSupport.wake(live)
        let putAway = store.openTab(url: try TestSupport.url("https://put-away.test/"))
        store.pinToSpace(putAway)
        TestSupport.wake(putAway)
        // Its × puts the page away; the space shows the other pinned tab.
        store.dismiss(putAway)
        #expect(putAway.isSuspended)
        #expect(store.selectedTab?.id == live.id)

        // A regular tab, then closed: the put-away tab sits right above it in the list, but the
        // space goes back to a tab that still has its page.
        let regular = store.openTab(url: try TestSupport.url("https://regular.test/"))
        #expect(store.tabs(in: space).map(\.id) == [live.id, putAway.id, regular.id])
        store.closeSelectedTab()
        #expect(store.selectedTab?.id == live.id)
        #expect(putAway.isSuspended)

        // With no page left anywhere and no regular tab, nothing is selected rather than a pinned
        // tab loading by itself.
        let another = store.openTab(url: try TestSupport.url("https://another.test/"))
        store.dismiss(live)
        #expect(store.selectedTab?.id == another.id)
        store.close(another)
        #expect(store.selectedTab == nil)
    }

    @Test func goingBackToAndUpdatingThePinnedPage() throws {
        let store = TestSupport.makeStore()
        let tab = store.openTab(url: try TestSupport.url("https://site.test/"))
        store.pinToSpace(tab)
        tab.url = try TestSupport.url("https://site.test/docs")
        tab.title = "Docs"

        store.updatePinnedPage(of: tab)
        #expect(tab.pinnedPage == PinnedPage(url: try TestSupport.url("https://site.test/docs"), title: "Docs"))
        #expect(!tab.hasLeftPinnedPage)

        tab.url = try TestSupport.url("https://other.test/")
        #expect(tab.hasLeftPinnedPage)
        store.goToPinnedPage(tab)
        #expect(tab.url?.absoluteString == "https://site.test/docs")
        #expect(tab.title == "Docs")
        #expect(store.selectedTab?.id == tab.id)
    }

    @Test func pinnedPageIgnoresTrailingSlashAndFragment() throws {
        let page = PinnedPage(url: try TestSupport.url("https://Example.com"), title: "")
        #expect(page.matches(try TestSupport.url("https://example.com/")))
        #expect(page.matches(try TestSupport.url("https://example.com/#top")))
        #expect(!page.matches(try TestSupport.url("https://example.com/about")))
        #expect(!page.matches(nil))
    }

    // MARK: Auto-archive

    @Test func tabsPinnedToTheSpaceAreNeverArchived() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let defaults = try TestSupport.makeDefaults()
        defaults.set(12, forKey: DefaultsKey.archiveAfterHours)
        let tabs = try TestSupport.openTabs(["https://pinned.test/", "https://filed.test/", "https://stale.test/", "https://selected.test/"], in: store)
        store.pinToSpace(tabs[0])
        let folder = try #require(store.newFolder(in: space))
        store.pinToSpace(tabs[1], in: folder)

        store.runMaintenance(now: Date.now.addingTimeInterval(1000 * 3600), defaults: defaults)
        #expect(space.pinnedListURLs == ["https://pinned.test/", "https://filed.test/"])
        #expect(space.tabURLs == ["https://selected.test/"])
        #expect(store.recentlyClosed.map(\.url?.absoluteString) == ["https://stale.test/"])
    }

    // MARK: Spaces and profiles

    @Test func aPinnedTabMovedToAnotherSpaceStaysPinned() throws {
        let store = TestSupport.makeStore()
        let home = store.activeSpace
        let tab = store.openTab(url: try TestSupport.url("https://a.test/"))
        let folder = try #require(store.newFolder(in: home))
        store.pinToSpace(tab, in: folder)
        let work = store.addSpace(name: "Work", profileID: store.addProfile(name: "Work").id)

        store.move(tab, to: work)
        #expect(folder.children.isEmpty)
        let moved = try #require(work.pinnedListTabs.first)
        #expect(moved.profileID == work.profileID)
        #expect(moved.pinnedPage?.url.absoluteString == "https://a.test/")
    }

    @Test func switchingProfilesKeepsTheFolders() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tab = store.openTab(url: try TestSupport.url("https://a.test/"))
        let folder = try #require(store.newFolder(in: space))
        store.pinToSpace(tab, in: folder)
        let work = store.addProfile(name: "Work")

        store.setProfile(work.id, for: space)
        let rebuilt = try #require(folder.children.first?.tab)
        #expect(rebuilt.id == tab.id)
        #expect(rebuilt !== tab)
        #expect(rebuilt.profileID == work.id)
        #expect(rebuilt.pinnedPage == tab.pinnedPage)
        #expect(store.selectedTab(in: space)?.id == tab.id)
    }

    // MARK: Saving

    @Test func thePinnedListSurvivesARelaunch() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/", "https://d.test/"], in: store)
        store.pinToTop(tabs[3])
        store.pinToSpace(tabs[0])
        let outer = try #require(store.newFolder(in: space))
        store.renameFolder(outer, to: "Outer")
        let inner = try #require(store.newFolder(in: space, parent: outer))
        store.renameFolder(inner, to: "Inner")
        store.toggleCollapsed(inner)
        store.pinToSpace(tabs[1], in: inner)
        tabs[1].url = try TestSupport.url("https://b.test/away")
        store.select(tabs[1])
        store.saveNow()

        let restoredStore = TestSupport.makeStore(stateURL: stateURL)
        let restored = restoredStore.activeSpace
        #expect(restored.record.pinnedItems == space.record.pinnedItems)
        #expect(restoredStore.favoriteURLs == ["https://d.test/"])
        #expect(restored.tabURLs == ["https://c.test/"])
        let restoredOuter = try #require(restored.folder(id: outer.id))
        let restoredInner = try #require(restored.folder(id: inner.id))
        #expect(restoredOuter.name == "Outer")
        #expect(!restoredOuter.isCollapsed)
        #expect(restoredInner.isCollapsed)
        #expect(restored.depth(of: restoredInner) == 2)
        // The tab that was showing, inside a closed folder, is still the one showing.
        #expect(restoredStore.selectedTab?.id == tabs[1].id)
        #expect(restoredStore.selectedTab?.hasLeftPinnedPage == true)
        #expect(restoredStore.selectedTab?.pinnedPage?.url.absoluteString == "https://b.test/")
    }

    @Test func pinnedEntriesAreSavedAsTabOrFolder() throws {
        let tab = TabRecord(id: UUID(), url: try TestSupport.url("https://a.test/"), title: "A", lastActiveAt: .now)
        let folder = PinnedFolderRecord(id: UUID(), name: "F", isCollapsed: true, children: [.tab(tab)])
        let items: [PinnedItemRecord] = [.tab(tab), .folder(folder)]
        let data = try JSONEncoder().encode(items)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(json.map { $0.keys.sorted() } == [["tab"], ["folder"]])
        #expect(try JSONDecoder().decode([PinnedItemRecord].self, from: data) == items)
    }

    /// A state file from before tabs could be pinned to a space (it has back/forward history, but no
    /// pinned list and no pinned pages) loads with everything where it was.
    @Test func stateFileFromBeforeThePinnedListStillLoads() throws {
        let json = """
            {
              "version": 1,
              "profiles": [{ "id": "11111111-1111-1111-1111-111111111111", "name": "Personal" }],
              "spaces": [{
                "id": "22222222-2222-2222-2222-222222222222",
                "name": "Home",
                "icon": "house.fill",
                "colorHex": "#2EC4B6",
                "profileID": "11111111-1111-1111-1111-111111111111",
                "pinned": [{
                  "id": "33333333-3333-3333-3333-333333333333",
                  "url": "https://example.com/",
                  "title": "Example",
                  "lastActiveAt": 770000000
                }],
                "tabs": [{
                  "id": "44444444-4444-4444-4444-444444444444",
                  "url": "https://swift.org/b",
                  "title": "Swift",
                  "lastActiveAt": 770000100,
                  "history": {
                    "entries": [{ "url": "https://swift.org/a", "title": "A" }, { "url": "https://swift.org/b", "title": "Swift" }],
                    "currentIndex": 1
                  }
                }],
                "selectedTabID": "44444444-4444-4444-4444-444444444444"
              }],
              "activeSpaceID": "22222222-2222-2222-2222-222222222222",
              "recentlyClosed": []
            }
            """
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        try Data(json.utf8).write(to: stateURL)

        let store = TestSupport.makeStore(stateURL: stateURL)
        let space = store.activeSpace
        #expect(store.favoriteURLs == ["https://example.com/"])
        #expect(space.pinnedItems.isEmpty)
        #expect(space.tabURLs == ["https://swift.org/b"])
        #expect(store.selectedTab?.savedBack.map(\.title) == ["A"])
        #expect(space.allTabs.allSatisfy { $0.pinnedPage == nil })
    }
}

extension Space {
    var pinnedListURLs: [String] { pinnedListTabs.map { $0.url?.absoluteString ?? "" } }
}
