import Foundation
import Testing
@testable import Base

/// What the command bar (⌘T / ⌘L) offers as you type. Results are checked synchronously, before
/// the history lookup returns, so they cover the address, open-tab and command rows.
struct CommandBarModelTests {
    private func kinds(_ model: CommandBarModel) -> [String] {
        model.items.map { item in
            switch item {
            case .open: "open"
            case .search: "search"
            case .tab(let tab, _): "tab:\(tab.url?.host() ?? "-")"
            case .history: "history"
            case .bookmark(let bookmark): "bookmark:\(bookmark.title)"
            case .command(let action): "command:\(action.title)"
            }
        }
    }

    private func makeModel(_ store: BrowserStore, mode: CommandBarState.Mode = .newTab, actions: [String] = []) -> CommandBarModel {
        let model = CommandBarModel(store: store, mode: mode)
        model.start(actions: actions.map { CommandBarAction(title: $0, icon: "star") {} })
        return model
    }

    @Test func startsEmptyForANewTab() {
        let model = makeModel(TestSupport.makeStore())
        #expect(model.query.isEmpty)
        #expect(model.items.isEmpty)
    }

    @Test func prefillsTheCurrentAddressWhenEditing() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://example.com/page"], in: store)
        let model = makeModel(store, mode: .editCurrentURL)
        #expect(model.query == "https://example.com/page")
        #expect(kinds(model).first == "open")
    }

    /// The text field is made, with the model's text, before the bar starts: it must have the
    /// address already, or ⌘L opens empty.
    @Test func hasTheCurrentAddressBeforeItStarts() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://example.com/page"], in: store)
        #expect(CommandBarModel(store: store, mode: .editCurrentURL).query == "https://example.com/page")
        #expect(CommandBarModel(store: store, mode: .newTab).query.isEmpty)
    }

    @Test func offersToOpenAddressesAndSearchPhrases() {
        let model = makeModel(TestSupport.makeStore())
        model.update(text: "example.com", allowCompletion: false)
        #expect(kinds(model) == ["open"])
        model.update(text: "how to tie a tie", allowCompletion: false)
        #expect(kinds(model) == ["search"])
    }

    @Test func findsOpenTabsAcrossSpacesExceptTheCurrentOne() throws {
        let store = TestSupport.makeStore()
        let home = store.activeSpace
        try TestSupport.openTabs(["https://docs.swift.test/", "https://forums.swift.test/"], in: store)
        store.addSpace(name: "Work")
        try TestSupport.openTabs(["https://blog.swift.test/", "https://unrelated.test/"], in: store)
        store.selectSpace(home) // forums.swift.test is the selected tab again

        let model = makeModel(store)
        model.update(text: "swift", allowCompletion: false)
        let tabRows = kinds(model).filter { $0.hasPrefix("tab:") }
        #expect(Set(tabRows) == ["tab:docs.swift.test", "tab:blog.swift.test"])
    }

    /// ↑/↓ put the selected row's address in the field, to go to or edit; back on the first row the
    /// typed text returns. The results stay those of the typed text.
    @Test func arrowsShowTheSelectedAddressInTheField() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://docs.swift.test/guide", "https://unrelated.test/"], in: store)
        let model = makeModel(store)
        var shown: [String] = []
        model.onShowText = { text, _ in shown.append(text) }
        model.update(text: "swift", allowCompletion: false)
        #expect(kinds(model) == ["search", "tab:docs.swift.test"])

        model.moveSelection(1)
        #expect(shown.last == "https://docs.swift.test/guide")
        #expect(model.query == "swift")
        #expect(kinds(model) == ["search", "tab:docs.swift.test"])

        model.moveSelection(1)
        #expect(shown.last == "swift")
    }

    @Test func showsAtMostThreeOpenTabs() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs((1...6).map { "https://site\($0).match.test/" }, in: store)
        let model = makeModel(store)
        model.update(text: "match", allowCompletion: false)
        #expect(kinds(model).filter { $0.hasPrefix("tab:") }.count == 3)
        #expect(model.items.count <= 8)
    }

    @Test func matchesCommandsByWordPrefix() {
        let model = makeModel(TestSupport.makeStore(), actions: ["New Space", "Toggle Sidebar", "Reopen Closed Tab"])
        model.update(text: "side", allowCompletion: false)
        #expect(kinds(model).contains("command:Toggle Sidebar"))
        model.update(text: "clo ta", allowCompletion: false)
        #expect(kinds(model).contains("command:Reopen Closed Tab"))
        model.update(text: "pace", allowCompletion: false) // not a word prefix
        #expect(!kinds(model).contains("command:New Space"))
    }

    @Test func arrowKeysWrapAroundTheResults() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://one.match.test/", "https://two.match.test/", "https://three.match.test/"], in: store)
        let model = makeModel(store)
        model.update(text: "match", allowCompletion: false)
        let count = model.items.count
        #expect(count == 3) // search row + the two tabs that aren't selected
        #expect(model.selection == 0)
        model.moveSelection(-1)
        #expect(model.selection == count - 1)
        model.moveSelection(1)
        #expect(model.selection == 0)
    }

    @Test func choosingATabRowSwitchesToIt() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://target.test/", "https://current.test/"], in: store)
        let model = makeModel(store)
        model.update(text: "target", allowCompletion: false)
        let index = try #require(kinds(model).firstIndex(of: "tab:target.test"))
        model.activate(index)
        #expect(store.selectedTab?.id == tabs[0].id)
    }

    @Test func enterOnATypedAddressOpensItInANewTab() {
        let store = TestSupport.makeStore()
        let model = makeModel(store)
        model.update(text: "example.com", allowCompletion: false)
        model.activateSelection()
        #expect(store.selectedTab?.url?.absoluteString == "https://example.com")
        #expect(store.activeSpace.tabs.count == 1)
    }

    @Test func bookmarksAreOfferedOncePerPageAndOpenWhenChosen() throws {
        let store = TestSupport.makeStore()
        store.bookmarks.importFolder(named: "Imported", children: [
            .page("Swift Documentation", try TestSupport.url("https://docs.swift.test/")),
            .folder("Work", [.page("Swift Forums", try TestSupport.url("https://forums.swift.test/"))]),
            .page("Cooking", try TestSupport.url("https://recipes.test/")),
        ])
        let model = makeModel(store)
        model.update(text: "swift", allowCompletion: false)
        #expect(kinds(model).filter { $0.hasPrefix("bookmark:") } == ["bookmark:Swift Documentation", "bookmark:Swift Forums"])

        let index = try #require(kinds(model).firstIndex(of: "bookmark:Swift Forums"))
        model.activate(index)
        #expect(store.selectedTab?.url?.absoluteString == "https://forums.swift.test/")

        // A bookmark that is already open is offered as the tab instead.
        let again = makeModel(store)
        try TestSupport.openTabs(["https://other.test/"], in: store)
        again.update(text: "forums", allowCompletion: false)
        #expect(kinds(again) .contains("tab:forums.swift.test"))
        #expect(!kinds(again).contains("bookmark:Swift Forums"))
    }

    // MARK: Looking the site up ahead of Return

    /// What a model asked to have looked up: "host" per call, and the profile each was for.
    private final class Lookups {
        var hosts: [String] = []
        var profiles: [UUID] = []
    }

    /// A model that notes its lookups instead of making them, and doesn't wait before one.
    private func makeLookupModel(_ store: BrowserStore, mode: CommandBarState.Mode = .newTab) -> (CommandBarModel, Lookups) {
        let lookups = Lookups()
        let model = CommandBarModel(store: store, mode: mode)
        model.lookupDelay = .zero
        model.lookUpHost = { host, profileID in
            lookups.hosts.append(host)
            lookups.profiles.append(profileID)
        }
        model.start(actions: [])
        return (model, lookups)
    }

    /// Waits for what a keystroke sets off: the history results, then the lookup they can lead to.
    private func settle(_ model: CommandBarModel) async {
        await model.historyTask?.value
        await model.lookupTask?.value
    }

    private func type(_ text: String, into model: CommandBarModel) async {
        model.update(text: text, allowCompletion: false)
        await settle(model)
    }

    @Test func looksUpABookmarkedSiteOnceWhileItsAddressIsTyped() async throws {
        let store = TestSupport.makeStore()
        store.bookmarks.add(url: try TestSupport.url("https://docs.swift.test/guide"), title: "Guide")
        let (model, lookups) = makeLookupModel(store)

        await type("docs.swift.test", into: model)
        #expect(lookups.hosts == ["docs.swift.test"])
        #expect(lookups.profiles == [store.activeSpace.profileID])

        // More of the same address, and the same address again: the site has been looked up.
        await type("docs.swift.test/gu", into: model)
        await type("https://docs.swift.test/guide", into: model)
        #expect(lookups.hosts == ["docs.swift.test"])
    }

    @Test func looksUpASiteTheProfileHasBeenTo() async throws {
        let store = TestSupport.makeStore()
        let visited = "visited-\(UUID().uuidString.lowercased()).test"
        let elsewhere = "elsewhere-\(UUID().uuidString.lowercased()).test"
        HistoryStore.shared.record(url: try TestSupport.url("https://www.\(visited)/page"), title: "", profileID: store.activeSpace.profileID)
        HistoryStore.shared.record(url: try TestSupport.url("https://\(elsewhere)/"), title: "", profileID: UUID())
        let (model, lookups) = makeLookupModel(store)

        // History files a site under its name without "www."; the name looked up is the one typed.
        await type(visited, into: model)
        await type("www.\(visited)", into: model)
        #expect(lookups.hosts == [visited, "www.\(visited)"])

        // Another profile's visits don't make a site known in this one.
        await type(elsewhere, into: model)
        #expect(lookups.hosts.count == 2)
    }

    @Test func looksUpTheSiteAnAddressIsCompletedTo() async throws {
        let store = TestSupport.makeStore()
        let host = "completed-\(UUID().uuidString.lowercased()).test"
        HistoryStore.shared.record(url: try TestSupport.url("https://\(host)/"), title: "", profileID: store.activeSpace.profileID)
        let (model, lookups) = makeLookupModel(store)

        // The completion arrives with the history results, and the lookup follows it.
        model.update(text: String(host.prefix(14)), allowCompletion: true)
        await settle(model)
        #expect(model.completion == host)
        #expect(lookups.hosts == [host])
    }

    @Test func neverLooksUpASiteTheUserHasNotBeenTo() async {
        let (model, lookups) = makeLookupModel(TestSupport.makeStore())
        await type("stranger-\(UUID().uuidString.lowercased()).test", into: model)
        await type("how to tie a tie", into: model)
        #expect(lookups.hosts.isEmpty)
    }

    @Test func neverLooksAnythingUpInAPrivateWindow() async throws {
        let store = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        store.bookmarks.add(url: try TestSupport.url("https://docs.swift.test/"), title: "Docs")
        let (model, lookups) = makeLookupModel(store)
        await type("docs.swift.test", into: model)
        #expect(lookups.hosts.isEmpty)
    }

    @Test func waitsForTheTypingToPause() async throws {
        let store = TestSupport.makeStore()
        store.bookmarks.add(url: try TestSupport.url("https://docs.swift.test/"), title: "Docs")
        store.bookmarks.add(url: try TestSupport.url("https://blog.swift.test/"), title: "Blog")
        let (model, lookups) = makeLookupModel(store)
        model.lookupDelay = .milliseconds(20)

        // Replaced before the wait is over: only what the text settles on is looked up.
        model.update(text: "docs.swift.test", allowCompletion: false)
        let overtaken = model.lookupTask
        model.update(text: "blog.swift.test", allowCompletion: false)
        await overtaken?.value
        await settle(model)
        #expect(lookups.hosts == ["blog.swift.test"])
    }

    @Test func aPageAskedForIsNotLookedUpAsWell() async throws {
        let store = TestSupport.makeStore()
        store.bookmarks.add(url: try TestSupport.url("https://docs.swift.test/"), title: "Docs")
        let (model, lookups) = makeLookupModel(store)
        model.lookupDelay = .milliseconds(20)

        model.update(text: "docs.swift.test", allowCompletion: false)
        let pending = model.lookupTask
        model.activateSelection()
        // Neither the lookup that was waiting nor one set off by history results arriving late.
        await pending?.value
        await settle(model)
        #expect(store.selectedTab?.url?.absoluteString == "https://docs.swift.test")
        #expect(lookups.hosts.isEmpty)
    }

    @Test func editingAnAddressLooksUpOtherSitesInTheTabsProfile() async throws {
        let store = TestSupport.makeStore()
        store.bookmarks.add(url: try TestSupport.url("https://docs.swift.test/"), title: "Docs")
        store.bookmarks.add(url: try TestSupport.url("https://blog.swift.test/"), title: "Blog")
        let tab = try TestSupport.openTabs(["https://docs.swift.test/page"], in: store)[0]

        // ⌘L starts on the address of the page showing: that site has nothing left to look up.
        let (model, lookups) = makeLookupModel(store, mode: .editCurrentURL)
        await settle(model)
        await type("docs.swift.test/other", into: model)
        #expect(lookups.hosts.isEmpty)

        await type("blog.swift.test", into: model)
        #expect(lookups.hosts == ["blog.swift.test"])
        #expect(lookups.profiles == [tab.profileID])
    }

    @Test func addressesThatNeedNoLookupAreLeftAlone() async throws {
        let store = TestSupport.makeStore()
        for address in ["http://localhost:3000/", "http://192.168.1.10/", "http://app.localhost/", "file:///tmp/page.html"] {
            store.bookmarks.add(url: try TestSupport.url(address), title: "")
        }
        let (model, lookups) = makeLookupModel(store)
        for text in ["localhost:3000", "192.168.1.10", "http://app.localhost/", "file:///tmp/page.html"] {
            await type(text, into: model)
        }
        #expect(lookups.hosts.isEmpty)
    }
}
