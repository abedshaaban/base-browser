import Foundation
import Testing
@testable import Base

/// Arc's sidebar coming over as spaces: reading `StorableSidebar.json`, then filling the store.
struct ArcImportTests {
    /// Two spaces in the default profile (one themed, with a folder three deep and a split view),
    /// one in another profile, and a favorites row for each profile.
    private static let sidebarJSON = """
    {"sidebar": {"containers": [{"global": {}}, {
      "topAppsContainerIDs": [{"default": true}, "top", {"custom": {"_0": {"directoryBasename": "Profile 2"}}}, "top2"],
      "spaces": [
        "s1", {"id": "s1", "title": "Work", "profile": {"default": true},
               "containerIDs": ["unpinned", "u1", "pinned", "p1"],
               "customInfo": {"iconType": {"emoji_v2": "📸", "emoji": 128248},
                 "windowTheme": {"primaryColorPalette": {"midTone": {"red": 0.5, "green": 0.54, "blue": 0.94, "alpha": 1}},
                   "background": {"single": {"_0": {"style": {"color": {"_0": {"blendedSingleColor": {"_0": {
                     "color": {"red": 0.9, "green": 0.9, "blue": 1, "alpha": 1}, "translucencyStyle": "dark",
                     "modifiers": {"intensityFactor": 0.5, "noiseFactor": 0.25, "overlay": "grain"}}}}}}}}}}}},
        "s2", {"id": "s2", "title": "Home", "profile": {"default": true}, "customInfo": {"iconType": {"icon": "planet"}},
               "newContainerIDs": [{"pinned": {}}, "p2", {"unpinned": {"_0": {"shared": {}}}}, "u2"]},
        "s3", {"id": "s3", "title": "Side", "profile": {"custom": {"_0": {"directoryBasename": "Profile 2"}}},
               "containerIDs": ["pinned", "p3", "unpinned", "u3"]}
      ],
      "items": [
        "top", {"id": "top", "childrenIds": ["fav"], "data": {"itemContainer": {}}},
        "fav", {"id": "fav", "childrenIds": [], "title": null, "data": {"tab": {"savedURL": "https://mail.test/", "savedTitle": "Mail"}}},
        "top2", {"id": "top2", "childrenIds": ["fav2"], "data": {"itemContainer": {}}},
        "fav2", {"id": "fav2", "childrenIds": [], "data": {"tab": {"savedURL": "https://side-mail.test/", "savedTitle": "Side Mail"}}},
        "p1", {"id": "p1", "childrenIds": ["t1", "f1", "split"], "data": {"itemContainer": {}}},
        "t1", {"id": "t1", "childrenIds": [], "title": "Renamed", "data": {"tab": {"savedURL": "https://one.test/", "savedTitle": "One"}}},
        "f1", {"id": "f1", "childrenIds": ["t2", "f2"], "title": "Project", "data": {"list": {}}},
        "t2", {"id": "t2", "childrenIds": [], "title": null, "data": {"tab": {"savedURL": "https://two.test/", "savedTitle": "Two"}}},
        "f2", {"id": "f2", "childrenIds": ["f3"], "title": "Deeper", "data": {"list": {}}},
        "f3", {"id": "f3", "childrenIds": ["f4"], "title": "Deepest", "data": {"list": {}}},
        "f4", {"id": "f4", "childrenIds": ["t3"], "title": "Too deep", "data": {"list": {}}},
        "t3", {"id": "t3", "childrenIds": [], "data": {"tab": {"savedURL": "https://three.test/", "savedTitle": "Three"}}},
        "split", {"id": "split", "childrenIds": ["t4", "t5"], "data": {"splitView": {}}},
        "t4", {"id": "t4", "childrenIds": [], "data": {"tab": {"savedURL": "https://left.test/", "savedTitle": "Left"}}},
        "t5", {"id": "t5", "childrenIds": [], "data": {"tab": {"savedURL": "arc://easel", "savedTitle": "Easel"}}},
        "u1", {"id": "u1", "childrenIds": ["t6"], "data": {"itemContainer": {}}},
        "t6", {"id": "t6", "childrenIds": [], "data": {"tab": {"savedURL": "https://today.test/", "savedTitle": "Today"}}},
        "p2", {"id": "p2", "childrenIds": [], "data": {"itemContainer": {}}},
        "u2", {"id": "u2", "childrenIds": [], "data": {"itemContainer": {}}},
        "p3", {"id": "p3", "childrenIds": ["t7"], "data": {"itemContainer": {}}},
        "t7", {"id": "t7", "childrenIds": [], "data": {"tab": {"savedURL": "https://side.test/", "savedTitle": "Side"}}},
        "u3", {"id": "u3", "childrenIds": [], "data": {"itemContainer": {}}}
      ]}]}}
    """

    private func sidebar(profile: String = "Default") throws -> ArcSidebar {
        try ArcSidebarReader.read(Data(Self.sidebarJSON.utf8)).profile(profile)
    }

    private func titles(_ items: [PinnedItem], indent: String = "") -> [String] {
        items.flatMap { item -> [String] in
            switch item {
            case .tab(let tab): [indent + tab.title]
            case .folder(let folder): [indent + "[\(folder.name)]"] + titles(folder.children, indent: indent + "  ")
            }
        }
    }

    // MARK: Reading

    @Test func readsEverySpaceWithItsProfileLookAndTabs() throws {
        let all = try ArcSidebarReader.read(Data(Self.sidebarJSON.utf8))
        #expect(all.spaces.map(\.title) == ["Work", "Home", "Side"])
        #expect(all.spaces.map(\.profile) == ["Default", "Default", "Profile 2"])
        #expect(all.favorites["Default"]?.map(\.title) == ["Mail"])
        #expect(all.favorites["Profile 2"]?.map(\.title) == ["Side Mail"])

        let work = all.spaces[0]
        #expect(work.icon == .emoji("📸"))
        #expect(all.spaces[1].icon == .symbol("planet"))
        // A split view's tabs sit side by side; a folder keeps its name.
        #expect(work.pinned.map(\.title) == ["Renamed", "Project", "Left", "Easel"])
        #expect(work.tabs.map(\.title) == ["Today"])

        let theme = try #require(work.theme)
        #expect(theme.colorHex == SpaceColor(red: 0.5, green: 0.54, blue: 0.94).hex)
        #expect(theme.intensity == 1.5)
        #expect(theme.grain == 0.25)
        #expect(theme.appearance == .dark)
        #expect(all.spaces[1].theme == nil)
    }

    @Test func onlyTheChosenProfilesSpacesAndFavorites() throws {
        let side = try sidebar(profile: "Profile 2")
        #expect(side.spaces.map(\.title) == ["Side"])
        #expect(side.favorites.keys.sorted() == ["Profile 2"])
    }

    // MARK: Importing

    @Test func spacesComeOverWithFoldersTabsAndFavorites() throws {
        let store = TestSupport.makeStore()
        let profileID = store.activeSpace.profileID
        let summary = store.importArcSidebar(try sidebar(), into: profileID)

        // The empty space a first launch makes gives way to Arc's.
        #expect(store.spaces.map(\.name) == ["Work", "Home"])
        #expect(store.activeSpace.name == "Work")
        #expect(summary == ArcImportSummary(spaces: 2, tabs: 6))

        let work = store.spaces[0]
        #expect(work.icon == "📸")
        #expect(work.appearance == .dark)
        #expect(work.tintIntensity == 1.5)
        // Folders go three deep in Base: the fourth level's tabs sit in the third. Arc's own pages
        // ("arc://") aren't web pages and stay behind.
        #expect(titles(work.pinnedItems) == ["Renamed", "[Project]", "  Two", "  [Deeper]", "    [Deepest]", "      Three", "Left"])
        #expect(work.pinnedListTabs.allSatisfy { $0.pinnedPage?.url == $0.url && $0.profileID == profileID })
        // Folders come in closed.
        #expect(work.allFolders.allSatisfy { $0.folder.isCollapsed })
        #expect(work.tabURLs == ["https://today.test/"])
        #expect(store.favoriteURLs == ["https://mail.test/"])
        #expect(store.favorites.allSatisfy { $0.profileID == profileID && $0.pinnedPage == nil })
        #expect(store.allTabs.allSatisfy { $0.owner === store && $0.isSuspended })

        // A space with nothing in it still comes over, with its icon.
        #expect(store.spaces[1].pinnedItems.isEmpty)
        #expect(store.spaces[1].icon == "globe.americas.fill")
    }

    @Test func importingAgainBringsOnlyWhatIsNew() throws {
        let store = TestSupport.makeStore()
        let profileID = store.activeSpace.profileID
        store.importArcSidebar(try sidebar(), into: profileID)
        let work = store.spaces[0]
        let before = titles(work.pinnedItems)

        #expect(store.importArcSidebar(try sidebar(), into: profileID).isEmpty)
        #expect(store.spaces.count == 2)
        #expect(titles(work.pinnedItems) == before)
        #expect(store.favorites.count == 1)

        // A page added to a folder in Arc since goes into the folder already there.
        var arc = try sidebar()
        arc.spaces[0].pinned[1].children.append(.page("New", try TestSupport.url("https://new.test/")))
        #expect(store.importArcSidebar(arc, into: profileID) == ArcImportSummary(spaces: 0, tabs: 1))
        #expect(work.allFolders.filter { $0.path == ["Project"] }.count == 1)
        #expect(work.folder(id: try #require(work.allFolders.first?.folder.id))?.children.last?.tab?.title == "New")
    }

    @Test func aSpaceOfTheSameNameIsFilledInAndKeepsItsLook() throws {
        let store = TestSupport.makeStore()
        let profileID = store.activeSpace.profileID
        let own = store.addSpace(name: "work", icon: "hammer.fill", profileID: profileID)
        let kept = store.openTab(url: try TestSupport.url("https://today.test/"), in: own)

        let summary = store.importArcSidebar(try sidebar(), into: profileID)
        // "Personal" isn't the only space any more, so it stays.
        #expect(store.spaces.map(\.name) == ["Personal", "work", "Home"])
        #expect(summary.spaces == 1)
        #expect(own.icon == "hammer.fill")
        #expect(own.tabs.map(\.id) == [kept.id])
        #expect(own.pinnedListTabs.count == 4)
    }

    @Test func aSpaceInUseIsNeverRemoved() throws {
        let store = TestSupport.makeStore()
        let personal = store.activeSpace
        try TestSupport.openTabs(["https://mine.test/"], in: store)
        store.importArcSidebar(try sidebar(), into: personal.profileID)
        #expect(store.spaces.first?.id == personal.id)
        #expect(store.activeSpaceID == personal.id)
    }

    @Test func arcIconsBecomeSymbolsOrEmoji() {
        #expect(BrowserStore.spaceIcon(for: .emoji("👷‍♂️")) == "👷‍♂️")
        #expect(BrowserStore.spaceIcon(for: .symbol("star")) == "star.fill")
        #expect(BrowserStore.spaceIcon(for: .symbol("not-a-symbol")) == nil)
        #expect(BrowserStore.spaceIcon(for: nil) == nil)
    }
}
