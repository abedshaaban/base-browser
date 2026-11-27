import AppKit
import Foundation
import Testing
@testable import Base

/// The right-click menu on a page: the items Base builds for links, selections and the page itself.
/// (The menu as a whole needs a live Chromium page, which the tests never start.)
@Suite(.serialized)
struct PageContextMenuTests {
    private let store = TestSupport.makeStore()

    private func menu(in store: BrowserStore? = nil) throws -> PageContextMenu {
        let store = store ?? self.store
        let tab = try store.selectedTab ?? TestSupport.openTabs(["https://page.test/article"], in: store)[0]
        return PageContextMenu(tab: tab, store: store)
    }

    private func titles(_ items: [NSMenuItem]) -> [String] {
        items.map { $0.isSeparatorItem ? "---" : $0.title }
    }

    private func choose(_ title: String, in items: [NSMenuItem]) throws {
        let item = try #require(items.first { $0.title == title })
        let menu = NSMenu()
        menu.addItem(item)
        menu.performActionForItem(at: 0)
    }

    // MARK: Links

    @Test func linkMenuOpensInTabs() throws {
        // The private-window item depends on whether the app's main window is up; it has its own test.
        let items = try menu().linkItems(for: try TestSupport.url("https://other.test/file.zip"))
        #expect(titles(items).filter { $0 != "Open Link in Private Window" } == ["Open Link in New Tab", "Open Link in Background Tab", "---"])
    }

    @Test func backgroundTabOpensNextToThePageWithoutTakingOver() throws {
        let page = try TestSupport.openTabs(["https://first.test/", "https://page.test/"], in: store)[1]
        let items = try menu().linkItems(for: try TestSupport.url("https://other.test/"))

        try choose("Open Link in Background Tab", in: items)
        #expect(store.selectedTab?.id == page.id)
        let urls = store.activeSpace.tabURLs
        let pageIndex = try #require(urls.firstIndex(of: "https://page.test/"))
        #expect(urls[pageIndex + 1] == "https://other.test/")

        try choose("Open Link in New Tab", in: items)
        #expect(store.selectedTab?.url?.absoluteString == "https://other.test/")
    }

    @Test func linkMenuListsOtherSpaces() throws {
        try TestSupport.openTabs(["https://page.test/"], in: store)
        let home = store.activeSpace
        store.addSpace(name: "Work")
        store.selectSpace(home)
        #expect(titles(try menu().linkItems(for: try TestSupport.url("https://other.test/"))).contains("Open Link in Space"))
    }

    @Test func privateWindowIsOfferedOnlyFromTheNormalWindow() throws {
        let previous = PrivateWindow.openLink
        PrivateWindow.openLink = { _ in }
        defer { PrivateWindow.openLink = previous }
        let link = try TestSupport.url("https://other.test/")
        #expect(titles(try menu().linkItems(for: link)).contains("Open Link in Private Window"))

        let privateStore = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        #expect(!titles(try menu(in: privateStore).linkItems(for: link)).contains("Open Link in Private Window"))
    }

    @Test func emailAddressIsReadFromMailLinks() throws {
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:someone@example.com?subject=Hi")) == "someone@example.com")
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:first%20last@example.com")) == "first last@example.com")
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:")) == nil)
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("https://example.com/")) == nil)
    }

    // MARK: Selection

    @Test func selectedTextIsSearched() throws {
        let titles = titles(try menu().selectionItems(for: "how to tie a tie, the long way round"))
        #expect(titles.count == 1)
        #expect(titles[0].hasPrefix("Search "))
        #expect(titles[0].hasSuffix("for “how to tie a tie, the long way…”"))
    }

    @Test func selectedAddressesCanBeVisited() throws {
        let items = try menu().selectionItems(for: "example.com/docs")
        #expect(titles(items).first == "Go to example.com/docs")
        #expect(items.count == 2)
        try choose("Go to example.com/docs", in: items)
        #expect(store.selectedTab?.url?.absoluteString == "https://example.com/docs")
    }

    @Test func selectedScriptsAreNeverOfferedAsAddresses() throws {
        let titles = titles(try menu().selectionItems(for: "javascript:alert(1)"))
        #expect(titles.count == 1)
        #expect(titles[0].hasPrefix("Search "))
    }

    @Test func passwordsStayOutOfTheMenu() {
        let info = ChromiumContextInfo()
        info.selection = "  hunter2 "
        #expect(PageContextMenu.usableSelection(in: info) == "hunter2")
        // An editable field that won't let its text be copied: a password field.
        info.isEditable = true
        info.canCopy = false
        #expect(PageContextMenu.usableSelection(in: info) == nil)
        info.selection = "   "
        info.isEditable = false
        #expect(PageContextMenu.usableSelection(in: info) == nil)
    }

    // MARK: The page itself

    @Test func pageMenuHasSavePrintAndSource() throws {
        let titles = titles(try menu().pageItems(for: try TestSupport.url("https://page.test/article")))
        #expect(titles == ["---", "Save Page As…", "Print…", "---", "Copy Page Link", "View Page Source"])
    }

    @Test func separatorsAreTidied() throws {
        let menu = try menu()
        let items = PageContextMenu.tidied([.separator(), menu.item("A") {}, .separator(), .separator(), menu.item("B") {}, .separator()])
        #expect(titles(items) == ["A", "---", "B"])
    }
}
