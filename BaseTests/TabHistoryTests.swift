import Foundation
import Testing
@testable import Base

/// The back/forward list Base keeps for Chromium tabs, which can't have one put back into a page.
/// Losing these means Back stops working after a relaunch, a suspended tab or "Reopen Closed Tab".
struct TabHistoryTests {
    private static func step(_ name: String) throws -> TabHistoryEntry {
        TabHistoryEntry(url: try TestSupport.url("https://\(name).test/"), title: name)
    }

    private static func steps(_ names: String...) throws -> [TabHistoryEntry] {
        try names.map(step)
    }

    @Test func aTabThatHasBeenNowhereElseSavesNoList() throws {
        #expect(TabHistory(back: [], current: try Self.step("a"), forward: []) == nil)
        let tab = Tab(profileID: UUID(), url: try TestSupport.url("https://a.test/"))
        #expect(tab.record.history == nil)
    }

    @Test func listKeepsItsOrderAndThePlaceInIt() throws {
        let history = try #require(TabHistory(back: try Self.steps("a", "b"), current: try Self.step("c"), forward: try Self.steps("d")))
        #expect(history.entries.map(\.title) == ["a", "b", "c", "d"])
        #expect(history.currentIndex == 2)
        #expect(history.back.map(\.title) == ["a", "b"])
        #expect(history.forward.map(\.title) == ["d"])
    }

    @Test func longListsKeepTheStepsNearestToThePageShowing() throws {
        let many = try (0..<(TabHistory.sideLimit + 20)).map { try Self.step("s\($0)") }
        let history = try #require(TabHistory(back: many, current: try Self.step("now"), forward: many))
        #expect(history.back.count == TabHistory.sideLimit)
        #expect(history.forward.count == TabHistory.sideLimit)
        #expect(history.back.last == many.last)
        #expect(history.forward.first == many.first)
        #expect(history.entries[history.currentIndex].title == "now")
    }

    @Test func damagedListIsIgnoredInsteadOfCrashing() throws {
        var history = try #require(TabHistory(back: try Self.steps("a"), current: try Self.step("b"), forward: []))
        history.currentIndex = 7
        #expect(history.back.isEmpty)
        #expect(history.forward.isEmpty)
        history.currentIndex = -1
        #expect(history.back.isEmpty)
        let tab = Tab(profileID: UUID(), url: try TestSupport.url("https://b.test/"), history: history)
        #expect(tab.savedBack.isEmpty)
        #expect(tab.record.history == nil)
    }

    @Test func stepsThatCannotBeLoadedAgainAreLeftOut() {
        #expect(TabHistoryEntry(address: "https://a.test/page", title: "A")?.url.absoluteString == "https://a.test/page")
        #expect(TabHistoryEntry(address: "file:///Users/me/page.html", title: "") != nil)
        #expect(TabHistoryEntry(address: "about:blank", title: "") != nil)
        #expect(TabHistoryEntry(address: "", title: "Blank") == nil)
        #expect(TabHistoryEntry(address: "view-source:https://a.test/", title: "") == nil)
        #expect(TabHistoryEntry(address: "chrome://gpu", title: "GPU") == nil)
        #expect(TabHistoryEntry(address: "blob:https://a.test/1234", title: "Blob") == nil)
        let long = "data:text/html," + String(repeating: "a", count: TabHistoryEntry.maximumAddressLength)
        #expect(TabHistoryEntry(address: long, title: "Long") == nil)
    }

    @Test func listSurvivesARelaunch() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        let history = try #require(TabHistory(back: try Self.steps("a", "b"), current: try Self.step("c"), forward: try Self.steps("d")))
        let tab = Tab(profileID: store.activeSpace.profileID, url: try TestSupport.url("https://c.test/"), title: "c", history: history)
        tab.owner = store
        store.insert(tab, into: store.activeSpace, after: nil)
        store.saveNow()

        let restored = try #require(TestSupport.makeStore(stateURL: stateURL).activeSpace.tabs.first)
        #expect(restored.url?.absoluteString == "https://c.test/")
        #expect(restored.savedBack.map(\.title) == ["a", "b"])
        #expect(restored.savedForward.map(\.title) == ["d"])
        #expect(restored.record.history == history)
    }

    @Test func savedStepsKeepBackAndForwardAvailable() throws {
        let history = try #require(TabHistory(back: try Self.steps("a"), current: try Self.step("b"), forward: try Self.steps("c")))
        let tab = Tab(profileID: UUID(), url: try TestSupport.url("https://b.test/"), history: history)
        // A page that has just been started has nowhere to go by itself.
        tab.pageHistoryChanged(canGoBack: false, canGoForward: false)
        #expect(tab.canGoBack)
        #expect(tab.canGoForward)

        let plain = Tab(profileID: UUID(), url: try TestSupport.url("https://b.test/"))
        plain.pageHistoryChanged(canGoBack: false, canGoForward: false)
        #expect(!plain.canGoBack)
        #expect(!plain.canGoForward)
        plain.pageHistoryChanged(canGoBack: true, canGoForward: false)
        #expect(plain.canGoBack)
        #expect(!plain.canGoForward)
    }

    @Test func goingSomewhereNewDropsTheSavedWayForward() throws {
        let history = try #require(TabHistory(back: try Self.steps("a"), current: try Self.step("b"), forward: try Self.steps("c")))
        let tab = Tab(profileID: UUID(), url: try TestSupport.url("https://b.test/"), history: history)
        // The page reports a step behind it: it has left the page it was started with.
        tab.pageHistoryChanged(canGoBack: true, canGoForward: false)
        #expect(tab.savedForward.isEmpty)
        #expect(!tab.canGoForward)
        #expect(tab.savedBack.map(\.title) == ["a"])
        #expect(tab.canGoBack)
    }

    @Test func reopenedAndMovedTabsKeepTheirList() throws {
        let store = TestSupport.makeStore()
        let history = try #require(TabHistory(back: try Self.steps("a"), current: try Self.step("b"), forward: []))
        let tab = Tab(profileID: store.activeSpace.profileID, url: try TestSupport.url("https://b.test/"), title: "b", history: history)
        tab.owner = store
        store.insert(tab, into: store.activeSpace, after: nil)

        store.close(tab)
        #expect(store.recentlyClosed.first?.history == history)
        store.reopenLastClosedTab()
        let reopened = try #require(store.selectedTab)
        #expect(reopened.savedBack.map(\.title) == ["a"])

        let home = store.activeSpace
        let other = store.addSpace(name: "Other", profileID: store.addProfile(name: "Other").id)
        store.move(reopened, to: other)
        #expect(home.tabs.isEmpty)
        #expect(other.tabs.first?.savedBack.map(\.title) == ["a"])
    }

    @Test func onlyTheLatestClosedTabsKeepTheirList() throws {
        let store = TestSupport.makeStore()
        let history = try #require(TabHistory(back: try Self.steps("a"), current: try Self.step("b"), forward: []))
        for _ in 0..<(BrowserStore.recentlyClosedWithHistory + 3) {
            let tab = Tab(profileID: store.activeSpace.profileID, url: try TestSupport.url("https://b.test/"), history: history)
            tab.owner = store
            store.insert(tab, into: store.activeSpace, after: nil)
            store.close(tab)
        }
        let withList = store.recentlyClosed.prefix { $0.history != nil }.count
        #expect(withList == BrowserStore.recentlyClosedWithHistory)
        #expect(store.recentlyClosed.dropFirst(withList).allSatisfy { $0.history == nil })
    }
}
