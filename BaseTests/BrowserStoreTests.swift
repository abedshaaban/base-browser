import Foundation
import Testing
@testable import Base

/// The tab / space / profile engine. No web views are created: tabs opened selected stay suspended.
struct BrowserStoreTests {
    // MARK: Fresh state

    @Test func freshStoreHasOneSpaceAndProfile() {
        let store = TestSupport.makeStore()
        #expect(store.profiles.map(\.name) == ["Personal"])
        #expect(store.spaces.count == 1)
        #expect(store.activeSpace.profileID == store.profiles[0].id)
        #expect(store.activeSpace.allTabs.isEmpty)
        #expect(store.selectedTab == nil)
    }

    // MARK: Opening

    @Test func newTabsGoOnTopAndAreSelected() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        #expect(store.activeSpace.tabURLs == ["https://c.test/", "https://b.test/", "https://a.test/"])
        #expect(store.selectedTab?.id == tabs[2].id)
        #expect(tabs.allSatisfy { $0.profileID == store.activeSpace.profileID })
    }

    @Test func tabOpenedFromAnotherLandsDirectlyBelowIt() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.openTab(url: try TestSupport.url("https://child.test/"), after: tabs[1])
        #expect(store.activeSpace.tabURLs == ["https://b.test/", "https://child.test/", "https://a.test/"])
    }

    @Test func backgroundTabDoesNotStealSelection() throws {
        let store = TestSupport.makeStore()
        let first = store.openTab(url: try TestSupport.url("https://a.test/"))
        store.openTab(url: nil, select: false)
        #expect(store.selectedTab?.id == first.id)
        #expect(store.activeSpace.tabs.count == 2)
    }

    @Test func typedInputOpensAddressOrSearch() {
        let store = TestSupport.makeStore()
        #expect(store.open(input: "example.com")?.url?.absoluteString == "https://example.com")
        #expect(store.open(input: "   ") == nil)
        #expect(store.activeSpace.tabs.count == 1)
    }

    @Test func duplicateSitsNextToTheOriginal() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        let copy = try #require(store.duplicate(tabs[1]))
        #expect(copy.id != tabs[1].id)
        #expect(store.activeSpace.tabURLs == ["https://b.test/", "https://b.test/", "https://a.test/"])
    }

    // MARK: Closing

    @Test func closingTheSelectedTabSelectsItsNeighbour() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        // Order is c, b, a. Closing the middle one selects the tab that takes its place.
        store.select(tabs[1])
        store.close(tabs[1])
        #expect(store.selectedTab?.id == tabs[0].id)
        // Closing the last one falls back to the tab above it.
        store.close(tabs[0])
        #expect(store.selectedTab?.id == tabs[2].id)
        store.closeSelectedTab()
        #expect(store.selectedTab == nil)
        #expect(store.activeSpace.allTabs.isEmpty)
    }

    @Test func closingABackgroundTabKeepsSelection() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.close(tabs[0])
        #expect(store.selectedTab?.id == tabs[1].id)
    }

    @Test func closedTabsCanBeReopenedMostRecentFirst() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        tabs[0].title = "Page A"
        store.close(tabs[0])
        store.close(tabs[1])
        #expect(store.recentlyClosed.map(\.url?.absoluteString) == ["https://b.test/", "https://a.test/"])

        store.reopenLastClosedTab()
        #expect(store.selectedTab?.url?.absoluteString == "https://b.test/")
        store.reopenLastClosedTab()
        #expect(store.selectedTab?.url?.absoluteString == "https://a.test/")
        #expect(store.selectedTab?.title == "Page A")
        #expect(store.recentlyClosed.isEmpty)

        store.reopenLastClosedTab() // nothing left: must be a no-op
        #expect(store.activeSpace.tabs.count == 2)
    }

    @Test func recentlyClosedIsLongButOnlyTheLatestKeepTheirHistory() throws {
        let store = TestSupport.makeStore()
        let total = BrowserStore.recentlyClosedLimit + 20
        for index in 0..<total {
            let tab = store.openTab(url: try TestSupport.url("https://site.test/\(index)"))
            tab.pendingInteractionState = Data([1, 2, 3])
            store.close(tab)
        }
        #expect(store.recentlyClosed.count == BrowserStore.recentlyClosedLimit)
        #expect(store.recentlyClosed.first?.url?.lastPathComponent == "\(total - 1)")
        let withHistory = store.recentlyClosed.prefix { $0.interactionState != nil }.count
        #expect(withHistory == BrowserStore.recentlyClosedWithHistory)
        #expect(store.recentlyClosed.dropFirst(withHistory).allSatisfy { $0.interactionState == nil })
        // An empty tab has nothing to come back to.
        store.close(store.openTab(url: nil))
        #expect(store.recentlyClosed.count == BrowserStore.recentlyClosedLimit)
        store.clearRecentlyClosed()
        #expect(store.recentlyClosed.isEmpty)
    }

    // MARK: Pinning and reordering

    @Test func pinningMovesBetweenLists() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        let space = store.activeSpace
        store.togglePin(tabs[0])
        store.togglePin(tabs[2])
        #expect(space.pinnedURLs == ["https://a.test/", "https://c.test/"])
        #expect(space.tabURLs == ["https://b.test/"])
        #expect(space.isPinned(tabs[0]))

        store.togglePin(tabs[0])
        #expect(space.pinnedURLs == ["https://c.test/"])
        #expect(space.tabURLs == ["https://a.test/", "https://b.test/"])
        #expect(space.allTabs.count == 3)
    }

    @Test func dragReorderClampsToListBounds() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        let space = store.activeSpace
        store.moveTab(tabs[2], pinned: false, to: 99)
        #expect(space.tabURLs == ["https://b.test/", "https://a.test/", "https://c.test/"])
        store.moveTab(tabs[2], pinned: true, to: -5)
        #expect(space.pinnedURLs == ["https://c.test/"])
        #expect(space.tabURLs == ["https://b.test/", "https://a.test/"])
        store.moveTab(tabs[2], pinned: false, to: 1)
        #expect(space.pinnedTabs.isEmpty)
        #expect(space.tabURLs == ["https://b.test/", "https://c.test/", "https://a.test/"])
    }

    // MARK: Keyboard selection

    @Test func tabShortcutsSelectByPositionAndWrap() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        store.selectTab(at: 0)
        #expect(store.selectedTab?.id == tabs[2].id)
        store.selectTab(at: -1) // ⌘9: last tab
        #expect(store.selectedTab?.id == tabs[0].id)
        store.selectAdjacentTab(offset: 1) // wraps to the first
        #expect(store.selectedTab?.id == tabs[2].id)
        store.selectAdjacentTab(offset: -1) // and back
        #expect(store.selectedTab?.id == tabs[0].id)
    }

    @Test func selectionShortcutsAreSafeWithNoTabs() {
        let store = TestSupport.makeStore()
        store.selectTab(at: 3)
        store.selectAdjacentTab(offset: 1)
        store.closeSelectedTab()
        #expect(store.selectedTab == nil)
    }

    // MARK: Spaces

    @Test func newSpaceBecomesActiveAndInheritsProfile() {
        let store = TestSupport.makeStore()
        let first = store.activeSpace
        let work = store.addSpace(name: "Work")
        #expect(store.activeSpaceID == work.id)
        #expect(work.profileID == first.profileID)
        #expect(work.colorHex == SpacePalette.colors[1])
        #expect(store.spaces.map(\.name) == ["Personal", "Work"])
    }

    @Test func spaceShortcutsWrapAndIgnoreBadIndexes() {
        let store = TestSupport.makeStore()
        let first = store.activeSpace
        let second = store.addSpace(name: "Two")
        store.selectAdjacentSpace(offset: 1)
        #expect(store.activeSpaceID == first.id)
        store.selectAdjacentSpace(offset: -1)
        #expect(store.activeSpaceID == second.id)
        store.selectSpace(at: 7)
        #expect(store.activeSpaceID == second.id)
        store.selectSpace(at: 0)
        #expect(store.activeSpaceID == first.id)
    }

    @Test func lastSpaceCannotBeDeleted() {
        let store = TestSupport.makeStore()
        store.deleteSpace(store.activeSpace)
        #expect(store.spaces.count == 1)
    }

    @Test func deletingTheActiveSpaceFallsBackToTheFirst() {
        let store = TestSupport.makeStore()
        let first = store.activeSpace
        let second = store.addSpace(name: "Two")
        store.deleteSpace(second)
        #expect(store.spaces.map(\.id) == [first.id])
        #expect(store.activeSpaceID == first.id)
    }

    @Test func selectingATabActivatesItsSpace() throws {
        let store = TestSupport.makeStore()
        let first = store.activeSpace
        let tab = store.openTab(url: try TestSupport.url("https://a.test/"))
        store.addSpace(name: "Two")
        #expect(store.selectedTab == nil)
        store.select(tab)
        #expect(store.activeSpaceID == first.id)
        #expect(store.selectedTab?.id == tab.id)
    }

    @Test func movingATabToAnotherSpaceAdoptsThatSpacesProfile() throws {
        let store = TestSupport.makeStore()
        let home = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        let workProfile = store.addProfile(name: "Work")
        let work = store.addSpace(name: "Work", profileID: workProfile.id)

        store.move(tabs[1], to: work)
        #expect(home.tabURLs == ["https://a.test/"])
        #expect(home.selectedTabID == tabs[0].id)
        #expect(work.tabURLs == ["https://b.test/"])
        #expect(work.tabs[0].profileID == workProfile.id)
    }

    // MARK: Profiles

    @Test func profileInUseOrLastOneCannotBeRemoved() {
        let store = TestSupport.makeStore()
        let personal = store.profiles[0]
        #expect(!store.canRemoveProfile(personal.id)) // the only profile

        let work = store.addProfile(name: "Work")
        #expect(store.canRemoveProfile(work.id)) // unused
        #expect(!store.canRemoveProfile(personal.id)) // used by the Personal space

        let space = store.addSpace(name: "Work", profileID: work.id)
        #expect(!store.canRemoveProfile(work.id))
        #expect(store.spaces(using: work.id).map(\.id) == [space.id])

        store.renameProfile(work.id, to: "Office")
        #expect(store.profile(id: work.id)?.name == "Office")
    }

    @Test func switchingASpacesProfileKeepsItsTabs() throws {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.togglePin(tabs[0])
        let work = store.addProfile(name: "Work")

        store.setProfile(work.id, for: space)
        #expect(space.profileID == work.id)
        #expect(space.pinnedTabs.map(\.id) == [tabs[0].id])
        #expect(space.tabs.map(\.id) == [tabs[1].id])
        #expect(space.allTabs.allSatisfy { $0.profileID == work.id })
        #expect(space.selectedTab?.id == tabs[1].id)

        store.setProfile(UUID(), for: space) // unknown profile: ignored
        #expect(space.profileID == work.id)
    }

    // MARK: Lifecycle events (the extension host depends on these)

    @Test func tabEventsFireInOrder() throws {
        let store = TestSupport.makeStore()
        var log: [String] = []
        store.tabEventObservers.append { event in
            switch event {
            case .opened(let tab): log.append("opened \(tab.url?.host() ?? "-")")
            case .closed(let tab): log.append("closed \(tab.url?.host() ?? "-")")
            case .activated(let tab, let previous): log.append("activated \(tab.url?.host() ?? "-") from \(previous?.url?.host() ?? "-")")
            }
        }
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.select(tabs[1]) // already selected: no event
        store.close(tabs[1])
        #expect(log == [
            "opened a.test", "activated a.test from -",
            "opened b.test", "activated b.test from a.test",
            "closed b.test",
        ])
    }

    // MARK: Auto-archive

    @Test func staleTabsAreArchivedButPinnedAndSelectedSurvive() throws {
        let store = TestSupport.makeStore()
        let defaults = try TestSupport.makeDefaults()
        defaults.set(12, forKey: DefaultsKey.archiveAfterHours)
        let tabs = try TestSupport.openTabs(["https://pinned.test/", "https://stale.test/", "https://selected.test/"], in: store)
        store.togglePin(tabs[0])

        store.runMaintenance(now: Date.now.addingTimeInterval(11 * 3600), defaults: defaults)
        #expect(store.activeSpace.allTabs.count == 3)

        store.runMaintenance(now: Date.now.addingTimeInterval(13 * 3600), defaults: defaults)
        #expect(store.activeSpace.pinnedURLs == ["https://pinned.test/"])
        #expect(store.activeSpace.tabURLs == ["https://selected.test/"])
        #expect(store.recentlyClosed.map(\.url?.absoluteString) == ["https://stale.test/"])
    }

    @Test func archivingCanBeTurnedOff() throws {
        let store = TestSupport.makeStore()
        let defaults = try TestSupport.makeDefaults()
        defaults.set(0, forKey: DefaultsKey.archiveAfterHours)
        try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.runMaintenance(now: Date.now.addingTimeInterval(1000 * 3600), defaults: defaults)
        #expect(store.activeSpace.tabs.count == 2)
    }

    // MARK: Closing groups of tabs

    @Test func closingOtherTabsKeepsPinnedOnesAndSelectsTheSurvivor() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://pinned.test/", "https://a.test/", "https://keep.test/", "https://b.test/"], in: store)
        store.togglePin(tabs[0])
        #expect(store.selectedTab?.id == tabs[3].id)

        #expect(store.hasOtherTabs(than: tabs[2]))
        store.closeOtherTabs(keeping: tabs[2])
        #expect(store.activeSpace.tabURLs == ["https://keep.test/"])
        #expect(store.activeSpace.pinnedURLs == ["https://pinned.test/"])
        #expect(store.selectedTab?.id == tabs[2].id)
        #expect(!store.hasOtherTabs(than: tabs[2]))
        // They can still be brought back one by one.
        #expect(store.recentlyClosed.count == 2)
    }

    @Test func closingTabsAfterOneLeavesTheEarlierOnes() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/", "https://d.test/"], in: store)
        let order = store.activeSpace.tabs
        store.select(order[0])

        #expect(store.hasTabs(after: order[1]))
        store.closeTabs(after: order[1])
        #expect(store.activeSpace.tabs.map(\.id) == [order[0].id, order[1].id])
        // The selected tab wasn't among the closed ones, so it stays selected.
        #expect(store.selectedTab?.id == order[0].id)
        #expect(!store.hasTabs(after: order[1]))

        // Pinned tabs have nothing "after" them to close.
        store.togglePin(order[0])
        #expect(!store.hasTabs(after: order[0]))
        store.closeTabs(after: order[0])
        #expect(store.activeSpace.tabs.count == 1)
    }

    // MARK: Toasts

    @Test func aNewToastReplacesTheOneOnScreen() {
        let store = TestSupport.makeStore()
        #expect(store.commandBar.toast == nil)
        store.showToast("Link Copied", symbol: "link")
        store.showToast("Zoom 125%")
        #expect(store.commandBar.toast?.message == "Zoom 125%")
        #expect(store.commandBar.toast?.symbol == "checkmark.circle.fill")
    }
}
