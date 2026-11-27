import Foundation
import Testing
@testable import Base

/// Saving and restoring the session. Losing these means users lose their tabs on relaunch.
struct PersistenceTests {
    @Test func testRunsNeverUseTheRealProfile() {
        #expect(AppPaths.isRunningTests)
        let realSupport = URL.applicationSupportDirectory.path()
        #expect(!AppPaths.supportDirectory.path().hasPrefix(realSupport))
        #expect(!BrowserStore.defaultStateURL.path().hasPrefix(realSupport))
        #expect(!HistoryStore.defaultDatabaseURL.path().hasPrefix(realSupport))
        #expect(!PageEngine.rootDirectory.path().hasPrefix(realSupport))
        #expect(!ExtensionInstaller.directory.path().hasPrefix(realSupport))
    }

    @Test func sessionSurvivesARelaunch() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let home = store.activeSpace
        let homeTabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        homeTabs[0].title = "Page A"
        store.pinToTop(homeTabs[0])
        store.close(homeTabs[1])
        let workProfile = store.addProfile(name: "Work")
        let work = store.addSpace(name: "Work", icon: "briefcase.fill", colorHex: "#FF6B6B", profileID: workProfile.id)
        let workTab = store.openTab(url: try TestSupport.url("https://work.test/"))
        work.theme = SpaceTheme(colorHex: "#FF6B6B", intensity: 1.6, appearance: .dark, grain: 0.4)
        store.saveNow()

        let restored = TestSupport.makeStore(stateURL: stateURL)
        #expect(restored.profiles == store.profiles)
        #expect(restored.spaces.map(\.id) == [home.id, work.id])
        #expect(restored.activeSpaceID == work.id)
        #expect(restored.selectedTab?.id == workTab.id)
        #expect(restored.recentlyClosed.map(\.url?.absoluteString) == ["https://b.test/"])

        let restoredHome = try #require(restored.spaces.first)
        #expect(restored.favorites.map(\.id) == [homeTabs[0].id])
        #expect(restored.favorites.first?.title == "Page A")
        // Pinned in Home, it stays in Home's profile though Work is showing.
        #expect(restored.favorites.first?.profileID == home.profileID)
        #expect(restoredHome.tabURLs == ["https://c.test/"])
        #expect(restoredHome.selectedTabID == homeTabs[2].id)

        let restoredWork = try #require(restored.spaces.last)
        #expect(restoredWork.name == "Work")
        #expect(restoredWork.icon == "briefcase.fill")
        #expect(restoredWork.theme == SpaceTheme(colorHex: "#FF6B6B", intensity: 1.6, appearance: .dark, grain: 0.4))
        // The usual theme is saved as nothing at all, as older versions wrote it.
        #expect(restoredHome.record.appearance == nil && restoredHome.record.grain == nil)
        #expect(restoredWork.profileID == workProfile.id)
        #expect(restoredWork.allTabs.allSatisfy { $0.profileID == workProfile.id && $0.isSuspended })
    }

    /// A state file exactly as version 0.1.0 writes it (on WebKit, with `interactionState`). If this stops
    /// loading, an update would silently reset every existing user's spaces and tabs: migrate the format
    /// instead of editing this.
    @Test func stateFileFromVersion010StillLoads() throws {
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
                  "url": "https://swift.org/",
                  "title": "Swift",
                  "lastActiveAt": 770000100.5,
                  "interactionState": "AAEC"
                }, {
                  "id": "55555555-5555-5555-5555-555555555555",
                  "title": "",
                  "lastActiveAt": 770000200
                }],
                "selectedTabID": "44444444-4444-4444-4444-444444444444"
              }],
              "activeSpaceID": "22222222-2222-2222-2222-222222222222",
              "recentlyClosed": [{
                "id": "66666666-6666-6666-6666-666666666666",
                "url": "https://closed.test/",
                "title": "Closed",
                "lastActiveAt": 769999000
              }]
            }
            """
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        try Data(json.utf8).write(to: stateURL)

        let store = TestSupport.makeStore(stateURL: stateURL)
        let space = store.activeSpace
        #expect(store.profiles.map(\.name) == ["Personal"])
        #expect(space.name == "Home")
        #expect(space.icon == "house.fill")
        #expect(space.colorHex == "#2EC4B6")
        #expect(store.favoriteURLs == ["https://example.com/"])
        #expect(space.pinnedItems.isEmpty)
        #expect(space.tabs.map(\.title) == ["Swift", ""])
        #expect(space.tabs.last?.url == nil)
        #expect(store.selectedTab?.url?.absoluteString == "https://swift.org/")
        #expect(store.selectedTab?.lastActiveAt == Date(timeIntervalSinceReferenceDate: 770_000_100.5))
        // WebKit's saved back/forward state means nothing to Chromium: the tab reopens at its address.
        #expect(store.selectedTab?.savedBack.isEmpty == true)
        #expect(store.recentlyClosed.map(\.title) == ["Closed"])

        // Saved again, the tabs are all still there and the WebKit state is gone.
        store.saveNow()
        let saved = try String(contentsOf: stateURL, encoding: .utf8)
        #expect(!saved.contains("interactionState"))
        #expect(TestSupport.makeStore(stateURL: stateURL).activeSpace.tabs.map(\.id) == space.tabs.map(\.id))
    }

    @Test func corruptStateFileStartsFreshInsteadOfCrashing() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        try Data("{ not json".utf8).write(to: stateURL)
        let store = TestSupport.makeStore(stateURL: stateURL)
        #expect(store.spaces.count == 1)
        #expect(store.profiles.count == 1)
        #expect(store.activeSpace.allTabs.isEmpty)
    }

    @Test func danglingActiveSpaceFallsBackToTheFirstSpace() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let profile = Profile(id: UUID(), name: "Personal")
        let space = SpaceRecord(id: UUID(), name: "Only", icon: "circle.fill", colorHex: "#7C5CFF", profileID: profile.id, pinned: [], tabs: [])
        let state = AppStateRecord(profiles: [profile], spaces: [space], activeSpaceID: UUID())
        try JSONEncoder().encode(state).write(to: stateURL)

        let store = TestSupport.makeStore(stateURL: stateURL)
        #expect(store.activeSpaceID == space.id)
        #expect(store.activeSpace.name == "Only")
    }
}
