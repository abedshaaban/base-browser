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
}
