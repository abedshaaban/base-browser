import AppKit
import Foundation
import Testing
@testable import Base

/// The right-click menu on a page. Each test starts from a menu shaped like the one WebKit builds
/// (items carrying WebKit's identifiers) and checks what the browser turns it into.
@Suite(.serialized)
struct PageContextMenuTests {
    private typealias Item = PageContextMenu.WebKitItem

    private let store = TestSupport.makeStore()

    /// A stand-in for WebKit's menu; `nil` is a separator.
    private func webKitMenu(_ items: [Item?], extra: [String] = []) -> NSMenu {
        let menu = NSMenu()
        for id in items {
            guard let id else { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: "WebKit:\(id)", action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            menu.addItem(item)
        }
        for title in extra { menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: "")) }
        return menu
    }

    private func customized(_ menu: NSMenu, _ info: PageContextInfo, in store: BrowserStore? = nil) throws -> [String] {
        let store = store ?? self.store
        let tab = try store.selectedTab ?? TestSupport.openTabs(["https://page.test/article"], in: store)[0]
        PageContextMenu(info: info, tab: tab, store: store).customize(menu)
        return menu.items.map { $0.isSeparatorItem ? "---" : $0.title }
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let index = try #require(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: index)
    }

    // MARK: Links

    @Test func linkMenuOpensInTabsAndDownloads() throws {
        let menu = webKitMenu([.openLinkInNewWindow, .downloadLinkedFile, .copyLink])
        // The private-window item depends on whether the app's main window is up; it has its own test.
        let titles = try customized(menu, PageContextInfo(linkURL: try TestSupport.url("https://other.test/file.zip")))
            .filter { $0 != "Open Link in Private Window" }
        #expect(titles == [
            "Open Link in New Tab", "Open Link in Background Tab", "---", "Download Linked File", "WebKit:copyLink",
        ])
    }

    @Test func backgroundTabOpensNextToThePageWithoutTakingOver() throws {
        let page = try TestSupport.openTabs(["https://first.test/", "https://page.test/"], in: store)[1]
        let menu = webKitMenu([.openLinkInNewWindow, .copyLink])
        _ = try customized(menu, PageContextInfo(linkURL: try TestSupport.url("https://other.test/")))

        try choose("Open Link in Background Tab", in: menu)
        #expect(store.selectedTab?.id == page.id)
        let urls = store.activeSpace.tabURLs
        let pageIndex = try #require(urls.firstIndex(of: "https://page.test/"))
        #expect(urls[pageIndex + 1] == "https://other.test/")

        try choose("Open Link in New Tab", in: menu)
        #expect(store.selectedTab?.url?.absoluteString == "https://other.test/")
    }

    @Test func linkMenuListsOtherSpaces() throws {
        try TestSupport.openTabs(["https://page.test/"], in: store)
        let home = store.activeSpace
        store.addSpace(name: "Work")
        store.selectSpace(home)
        let titles = try customized(webKitMenu([.openLinkInNewWindow]), PageContextInfo(linkURL: try TestSupport.url("https://other.test/")))
        #expect(titles.contains("Open Link in Space"))
    }

    @Test func privateWindowIsOfferedOnlyFromTheNormalWindow() throws {
        let previous = PrivateWindow.openLink
        PrivateWindow.openLink = { _ in }
        defer { PrivateWindow.openLink = previous }
        let info = PageContextInfo(linkURL: try TestSupport.url("https://other.test/"))
        #expect(try customized(webKitMenu([.openLinkInNewWindow]), info).contains("Open Link in Private Window"))

        let privateStore = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        #expect(try !customized(webKitMenu([.openLinkInNewWindow]), info, in: privateStore).contains("Open Link in Private Window"))
    }

    @Test func mailLinksOfferTheAddressInsteadOfATab() throws {
        let menu = webKitMenu([.openLinkInNewWindow, .downloadLinkedFile, .copyLink])
        let titles = try customized(menu, PageContextInfo(linkURL: try TestSupport.url("mailto:someone@example.com?subject=Hi")))
        #expect(titles == ["WebKit:copyLink", "Copy Email Address"])
    }

    @Test func emailAddressIsReadFromMailLinks() throws {
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:someone@example.com?subject=Hi")) == "someone@example.com")
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:first%20last@example.com")) == "first last@example.com")
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("mailto:")) == nil)
        #expect(PageContextMenu.emailAddress(in: try TestSupport.url("https://example.com/")) == nil)
    }

    // MARK: Images, media, frames

    @Test func imageMenuSavesCopiesAndOpens() throws {
        let menu = webKitMenu([.openImageInNewWindow, .downloadImage, .copyImage])
        let titles = try customized(menu, PageContextInfo(imageURL: try TestSupport.url("https://cdn.test/cat.png")))
        #expect(titles == ["Open Image in New Tab", "Save Image to Downloads", "WebKit:copyImage", "Copy Image Address"])
    }

    @Test func inlineImagesKeepWebKitsOwnSaveItem() throws {
        // A data: image can't be fetched again by address, so WebKit's item (which has the pixels) stays.
        let menu = webKitMenu([.openImageInNewWindow, .downloadImage, .copyImage])
        let titles = try customized(menu, PageContextInfo(imageURL: try TestSupport.url("data:image/png;base64,AAAA")))
        #expect(titles.contains("WebKit:downloadImage"))
        #expect(!titles.contains("Save Image to Downloads"))
    }

    @Test func videoAndAudioOpenInTabsAndDownload() throws {
        let video = PageContextInfo(mediaURL: try TestSupport.url("https://cdn.test/clip.mp4"))
        #expect(try customized(webKitMenu([.openMediaInNewWindow, .downloadMedia]), video) == ["Open Video in New Tab", "Download Video"])

        let audio = PageContextInfo(mediaURL: try TestSupport.url("https://cdn.test/song.mp3"), mediaIsAudio: true)
        #expect(try customized(webKitMenu([.openMediaInNewWindow, .downloadMedia]), audio) == ["Open Audio in New Tab", "Download Audio"])
    }

    @Test func streamedVideoCannotBeOpenedElsewhere() throws {
        let stream = PageContextInfo(mediaURL: try TestSupport.url("blob:https://video.test/1234"))
        #expect(try customized(webKitMenu([.openMediaInNewWindow, .downloadMedia]), stream) == ["WebKit:downloadMedia"])
        // No media details at all: the "new window" item still must not survive.
        #expect(try customized(webKitMenu([.openMediaInNewWindow]), PageContextInfo()).isEmpty)
    }

    @Test func framesOpenInATab() throws {
        let info = PageContextInfo(frameURL: try TestSupport.url("https://embed.test/widget"))
        let menu = webKitMenu([.reload, nil, .openFrameInNewWindow])
        #expect(try customized(menu, info).contains("Open Frame in New Tab"))
        try choose("Open Frame in New Tab", in: menu)
        #expect(store.selectedTab?.url?.absoluteString == "https://embed.test/widget")

        #expect(try !customized(webKitMenu([.openFrameInNewWindow]), PageContextInfo(linkURL: nil)).contains("WebKit:openFrameInNewWindow"))
    }

    // MARK: Selection

    @Test func selectedTextIsSearched() throws {
        let titles = try customized(webKitMenu([.searchWeb]), PageContextInfo(selection: "how to tie a tie, the long way round"))
        #expect(titles.count == 1)
        #expect(titles[0].hasPrefix("Search "))
        #expect(titles[0].hasSuffix("for “how to tie a tie, the long way…”"))
    }

    @Test func selectedAddressesCanBeVisited() throws {
        let menu = webKitMenu([.searchWeb])
        let titles = try customized(menu, PageContextInfo(selection: "example.com/docs"))
        #expect(titles.first == "Go to example.com/docs")
        #expect(titles.count == 2)
        try choose("Go to example.com/docs", in: menu)
        #expect(store.selectedTab?.url?.absoluteString == "https://example.com/docs")
    }

    @Test func selectedScriptsAreNeverOfferedAsAddresses() throws {
        let titles = try customized(webKitMenu([.searchWeb]), PageContextInfo(selection: "javascript:alert(1)"))
        #expect(titles.count == 1)
        #expect(titles[0].hasPrefix("Search "))
    }

    // MARK: The page itself

    @Test func pageMenuHasSavePrintAndSource() throws {
        let titles = try customized(webKitMenu([.reload], extra: ["Inspect Element"]), PageContextInfo())
        #expect(titles == [
            "WebKit:reload", "---", "Save Page As…", "Print…", "---", "Copy Page Link", "View Page Source", "Inspect Element",
        ])
    }

    @Test func pageItemsStayOutOfOtherMenus() throws {
        // Text fields get WebKit's editing menu, which has no Reload: nothing to hang the page items on.
        #expect(try customized(webKitMenu([], extra: ["Cut", "Copy", "Paste"]), PageContextInfo()) == ["Cut", "Copy", "Paste"])
        // And a click on a link is about the link, not the page.
        let onLink = try customized(webKitMenu([.openLinkInNewWindow, .reload]), PageContextInfo(linkURL: try TestSupport.url("https://other.test/")))
        #expect(!onLink.contains("Save Page As…"))
    }

    @Test func separatorsAreTidied() throws {
        let titles = try customized(webKitMenu([nil, .openMediaInNewWindow, nil, nil, .copyLink, nil]), PageContextInfo())
        #expect(titles == ["WebKit:copyLink"])
    }
}
