import Foundation
import Testing
@testable import Base

/// The favorites grid every space shares, the space's pinned list folding away under its name, and
/// "Clear" for the regular tabs.
struct FavoritesTests {
    /// Two spaces, two profiles, a favorite in the second space's profile.
    private func makeTwoSpaces() throws -> (BrowserStore, home: Space, work: Space, favorite: Tab) {
        let store = TestSupport.makeStore()
        let home = store.activeSpace
        let workProfile = store.addProfile(name: "Work")
        let work = store.addSpace(name: "Work", profileID: workProfile.id)
        let favorite = store.openTab(url: try TestSupport.url("https://mail.test/"), in: work)
        store.pinToTop(favorite)
        try TestSupport.openTabs(["https://home.test/"], in: store, space: home)
        return (store, home, work, favorite)
    }

    // MARK: In every space

    @Test func everySpaceShowsTheFavoritesAndSelectingOneStaysInTheSpace() throws {
        let (store, home, work, favorite) = try makeTwoSpaces()
        #expect(store.activeSpaceID == home.id)
        #expect(store.space(containing: favorite) == nil)
        #expect(store.tabs(in: home).first?.id == favorite.id)
        #expect(store.tabs(in: work).first?.id == favorite.id)

        store.select(favorite)
        #expect(store.activeSpaceID == home.id)
        #expect(home.selectedTabID == favorite.id)
        #expect(store.selectedTab?.id == favorite.id)
        #expect(store.isFavorite(favorite))

        // ⌘1 counts the favorites first, in whichever space.
        store.selectSpace(work)
        store.selectTab(at: 0)
        #expect(store.activeSpaceID == work.id)
        #expect(store.selectedTab?.id == favorite.id)
    }

    @Test func aFavoriteKeepsItsProfileAndTabsOpenedFromItShareIt() throws {
        let (store, home, work, favorite) = try makeTwoSpaces()
        #expect(favorite.profileID == work.profileID)
        store.select(favorite)

        // A link from it, while Home is showing: in Home's list, signed in as the favorite is.
        let link = store.openTab(url: try TestSupport.url("https://mail.test/message"), in: home, after: favorite)
        #expect(home.tabs.first?.id == link.id)
        #expect(link.profileID == work.profileID)
        let copy = try #require(store.duplicate(favorite))
        #expect(home.contains(copy))
        #expect(copy.profileID == work.profileID)

        // Every space has the favorites already, so it can't be moved to one.
        store.move(favorite, to: work)
        #expect(store.isFavorite(favorite))
        #expect(!work.contains(favorite))

        // Its profile stays in use while it is a favorite, even with no space left on it.
        work.profileID = home.profileID
        #expect(store.favoritesUse(favorite.profileID))
        #expect(!store.canRemoveProfile(favorite.profileID))
    }

    @Test func favoritesSurviveARelaunchAndAreNeverArchived() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let home = store.activeSpace
        let workProfile = store.addProfile(name: "Work")
        let work = store.addSpace(name: "Work", profileID: workProfile.id)
        let tabs = try TestSupport.openTabs(["https://mail.test/", "https://link.test/"], in: store, space: work)
        store.pinToTop(tabs[0])
        store.selectSpace(home)
        store.select(tabs[0])
        let link = store.openTab(url: try TestSupport.url("https://mail.test/message"), in: home, select: false, after: tabs[0])

        let defaults = try TestSupport.makeDefaults()
        defaults.set(12, forKey: DefaultsKey.archiveAfterHours)
        store.selectSpace(work)
        store.runMaintenance(now: Date.now.addingTimeInterval(13 * 3600), defaults: defaults)
        #expect(store.favoriteURLs == ["https://mail.test/"])
        #expect(home.tabs.isEmpty)
        store.saveNow()

        let restored = TestSupport.makeStore(stateURL: stateURL)
        #expect(restored.favorites.map(\.id) == [tabs[0].id])
        #expect(restored.favorites.first?.profileID == workProfile.id)
        #expect(restored.spaces.allSatisfy { !$0.contains(tabs[0]) })
        // Home was showing the favorite when it was left, and still is.
        let restoredHome = try #require(restored.spaces.first)
        #expect(restored.selectedTab(in: restoredHome)?.id == tabs[0].id)
        #expect(restored.recentlyClosed.contains { $0.id == link.id })

        let saved = try String(contentsOf: stateURL, encoding: .utf8)
        #expect(saved.contains("\"favorites\""))
    }

    @Test func aTabOpenedFromAFavoriteKeepsItsProfileAfterARelaunch() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let home = store.activeSpace
        let workProfile = store.addProfile(name: "Work")
        let work = store.addSpace(name: "Work", profileID: workProfile.id)
        let favorite = store.openTab(url: try TestSupport.url("https://mail.test/"), in: work)
        store.pinToTop(favorite)
        store.selectSpace(home)
        let link = store.openTab(url: try TestSupport.url("https://mail.test/message"), in: home, after: favorite)
        let own = store.openTab(url: try TestSupport.url("https://home.test/"), in: home)
        store.saveNow()

        let restored = TestSupport.makeStore(stateURL: stateURL)
        let restoredHome = try #require(restored.spaces.first)
        #expect(restoredHome.tab(id: link.id)?.profileID == workProfile.id)
        #expect(restoredHome.tab(id: own.id)?.profileID == home.profileID)
        // Only a tab that isn't in its space's profile says which one it is in.
        #expect(home.record.tabs.map(\.profileID) == [nil, workProfile.id])
    }

    // MARK: Moving in and out

    @Test func unpinningAFavoritePutsItInTheSpaceShowing() throws {
        let (store, home, work, favorite) = try makeTwoSpaces()
        let workTab = store.openTab(url: try TestSupport.url("https://work.test/"), in: work)
        // Showing in both spaces.
        store.select(favorite)
        store.selectSpace(home)
        store.select(favorite)
        #expect(work.selectedTabID == favorite.id)

        store.unpin(favorite)
        #expect(store.favorites.isEmpty)
        #expect(home.tabs.first?.id == favorite.id)
        #expect(store.selectedTab?.id == favorite.id)
        // It is only Home's now: Work moves on to one of its own.
        #expect(work.selectedTabID == workTab.id)
        // Its page goes with it, in the profile it has.
        #expect(favorite.profileID == work.profileID)
    }

    @Test func aFavoriteCanBeDraggedIntoTheSpacesPinnedList() throws {
        let (store, home, _, favorite) = try makeTwoSpaces()
        let folder = try #require(store.newFolder(in: home))
        #expect(store.movePinnedItem(favorite.id, in: home, to: folder, at: 0))
        #expect(store.favorites.isEmpty)
        #expect(home.isPinnedToSpace(favorite))
        #expect(favorite.pinnedPage?.url.absoluteString == "https://mail.test/")

        // And back to the grid, then to the regular tabs by dragging.
        store.moveTab(favorite, pinned: true, to: 0)
        #expect(store.favorites.map(\.id) == [favorite.id])
        #expect(folder.children.isEmpty)
        store.moveTab(favorite, pinned: false, to: 0, in: home)
        #expect(home.tabs.first?.id == favorite.id)
    }

    @Test func closingAFavoriteMovesEverySpaceShowingItOnAndCommandWOnlyPutsItsPageAway() throws {
        let (store, home, work, favorite) = try makeTwoSpaces()
        let homeTab = try #require(home.tabs.first)
        store.select(favorite)
        store.selectSpace(work)
        store.select(favorite)

        // ⌘W: still a favorite, and both spaces show something else.
        store.closeSelectedTab()
        #expect(store.isFavorite(favorite))
        #expect(home.selectedTabID != favorite.id)
        #expect(work.selectedTabID != favorite.id)

        // "Close Tab" from its menu lets it go for good, and it can be reopened.
        store.selectSpace(home)
        store.select(favorite)
        store.close(favorite)
        #expect(store.favorites.isEmpty)
        #expect(home.selectedTabID == homeTab.id)
        #expect(store.recentlyClosed.first?.id == favorite.id)
    }

    @Test func deletingASpaceKeepsTheFavorites() throws {
        let (store, _, work, favorite) = try makeTwoSpaces()
        store.deleteSpace(work)
        #expect(store.spaces.count == 1)
        #expect(store.favorites.map(\.id) == [favorite.id])
    }

    // MARK: Older state files

    /// Two spaces in two profiles, each with its own favorites grid (`pinned`), as files were saved
    /// before favorites were shared. Mail is a favorite three times, and Work was showing its copy.
    private static let perSpaceFavoritesFile = """
        {
          "version": 1,
          "profiles": [
            { "id": "11111111-1111-1111-1111-111111111111", "name": "Personal" },
            { "id": "11111111-2222-2222-2222-222222222222", "name": "Work" }
          ],
          "spaces": [{
            "id": "22222222-2222-2222-2222-222222222222",
            "name": "Home",
            "icon": "house.fill",
            "colorHex": "#2EC4B6",
            "profileID": "11111111-1111-1111-1111-111111111111",
            "pinned": [
              { "id": "33333333-0000-0000-0000-000000000001", "url": "https://mail.test/", "title": "Mail", "lastActiveAt": 770000000 },
              { "id": "33333333-0000-0000-0000-000000000002", "url": "https://calendar.test/", "title": "Calendar", "lastActiveAt": 770000000 },
              { "id": "33333333-0000-0000-0000-000000000003", "url": "https://mail.test/", "title": "Mail again", "lastActiveAt": 770000000 }
            ],
            "tabs": [{ "id": "44444444-0000-0000-0000-000000000001", "url": "https://swift.org/", "title": "Swift", "lastActiveAt": 770000100 }],
            "selectedTabID": "33333333-0000-0000-0000-000000000002",
            "pinnedItems": []
          }, {
            "id": "22222222-3333-3333-3333-333333333333",
            "name": "Work",
            "icon": "👷",
            "colorHex": "#FF6B6B",
            "profileID": "11111111-2222-2222-2222-222222222222",
            "pinned": [
              { "id": "33333333-0000-0000-0000-000000000004", "url": "https://mail.test/", "title": "Work Mail", "lastActiveAt": 770000000 },
              { "id": "33333333-0000-0000-0000-000000000005", "url": "https://drive.test/", "title": "Drive", "lastActiveAt": 770000000 }
            ],
            "tabs": [],
            "selectedTabID": "33333333-0000-0000-0000-000000000004"
          }],
          "activeSpaceID": "22222222-3333-3333-3333-333333333333",
          "recentlyClosed": []
        }
        """

    /// A state file from when each space had a favorites grid of its own (`pinned`). If this stops
    /// loading, an update would drop every user's favorites: migrate the format instead of editing this.
    @Test func eachSpacesOldFavoritesAreGatheredIntoOneGrid() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        try Data(Self.perSpaceFavoritesFile.utf8).write(to: stateURL)
        let personal = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let workProfile = try #require(UUID(uuidString: "11111111-2222-2222-2222-222222222222"))
        let keptMail = try #require(UUID(uuidString: "33333333-0000-0000-0000-000000000001"))

        let store = TestSupport.makeStore(stateURL: stateURL)
        // In space order, each address once (the first time it appears), each in its space's profile.
        #expect(store.favoriteURLs == ["https://mail.test/", "https://calendar.test/", "https://drive.test/"])
        #expect(store.favorites.map(\.title) == ["Mail", "Calendar", "Drive"])
        #expect(store.favorites.map(\.profileID) == [personal, personal, workProfile])
        let home = try #require(store.spaces.first)
        let work = try #require(store.spaces.last)
        #expect(home.allTabs.map(\.title) == ["Swift"])
        #expect(work.allTabs.isEmpty)
        #expect(!home.isPinnedListCollapsed)
        // Work was showing its copy of Mail, which was left out: it shows the one kept.
        #expect(work.selectedTabID == keptMail)
        #expect(store.selectedTab?.title == "Mail")
        #expect(store.selectedTab(in: home)?.title == "Calendar")

        // Saved again: one grid, the old field empty, and the next load changes nothing.
        store.saveNow()
        let saved = try JSONDecoder().decode(AppStateRecord.self, from: Data(contentsOf: stateURL))
        #expect(saved.spaces.allSatisfy { $0.pinned.isEmpty })
        #expect(saved.favorites?.map(\.profileID) == [personal, personal, workProfile])
        let reloaded = TestSupport.makeStore(stateURL: stateURL)
        #expect(reloaded.favorites.map(\.id) == store.favorites.map(\.id))
        #expect(reloaded.favorites.map(\.profileID) == [personal, personal, workProfile])
    }

    /// An empty grid in the new format isn't mistaken for an old file to gather from.
    @Test func gatheringLeavesTheNewFormatAlone() {
        let profile = Profile(id: UUID(), name: "Personal")
        let old = TabRecord(id: UUID(), url: URL(string: "https://old.test/"), title: "", lastActiveAt: .now)
        let space = SpaceRecord(id: UUID(), name: "Home", icon: "house.fill", colorHex: "#2EC4B6", profileID: profile.id, pinned: [old], tabs: [])
        let state = AppStateRecord(profiles: [profile], spaces: [space], favorites: [])
        #expect(BrowserStore.gatheringFavorites(state).favorites?.isEmpty == true)
    }

    // MARK: The space's name and "Clear"

    @Test func thePinnedListFoldsAwayExceptTheTabShowingAndStaysFolded() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        store.pinToSpace(tabs[0])
        store.pinToSpace(tabs[1])
        store.select(tabs[2])

        store.togglePinnedListCollapsed(in: space)
        #expect(space.isPinnedListCollapsed)
        #expect(PinnedRow.rows(in: space).isEmpty)
        store.select(tabs[1])
        #expect(PinnedRow.rows(in: space).map(\.id) == [tabs[1].id])
        store.saveNow()
        #expect(TestSupport.makeStore(stateURL: stateURL).activeSpace.isPinnedListCollapsed)

        // Pinning another tab opens the list, so it doesn't vanish.
        store.pinToSpace(tabs[2])
        #expect(!space.isPinnedListCollapsed)
        #expect(PinnedRow.rows(in: space).count == 3)
    }

    @Test func renamingASpaceIgnoresABlankName() {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        store.renameSpace(space, to: "  Poyesis ")
        #expect(space.name == "Poyesis")
        store.renameSpace(space, to: "   ")
        #expect(space.name == "Poyesis")
    }

    @Test func clearClosesOnlyRegularTabsAndTheyComeBackInOrder() throws {
        let (store, home, _, favorite) = try makeTwoSpaces()
        let pinned = store.openTab(url: try TestSupport.url("https://pinned.test/"), in: home)
        store.pinToSpace(pinned)
        try TestSupport.openTabs(["https://b.test/", "https://c.test/"], in: store, space: home)
        let order = home.tabURLs
        #expect(order == ["https://c.test/", "https://b.test/", "https://home.test/"])
        store.select(pinned)
        store.select(try #require(home.tabs.first))

        store.clearTabs(in: home)
        #expect(home.tabs.isEmpty)
        #expect(home.isPinnedToSpace(pinned))
        #expect(store.isFavorite(favorite))
        // The tab that was showing went. Nothing else has its page open (no page loads under
        // tests), and none is made to load: the space shows nothing until a tab is chosen.
        #expect(store.selectedTab == nil)

        for _ in order { store.reopenLastClosedTab() }
        #expect(home.tabURLs == order)
    }
}
