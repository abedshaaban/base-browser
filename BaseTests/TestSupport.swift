import Foundation
import Testing
@testable import Base

/// Shared fixtures. Every store built here lives in its own temporary directory, and Chromium
/// doesn't run under tests (no tab gets a page), so the suite never touches the network.
enum TestSupport {
    static func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "BaseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func makeStore(stateURL: URL? = nil) -> BrowserStore {
        BrowserStore(stateURL: stateURL ?? temporaryDirectory().appending(path: "state.json"))
    }

    static func url(_ string: String) throws -> URL {
        try #require(URL(string: string), "invalid test URL: \(string)")
    }

    /// Opens one selected tab per URL; the last one ends up on top and selected.
    @discardableResult
    static func openTabs(_ urls: [String], in store: BrowserStore, space: Space? = nil) throws -> [Tab] {
        try urls.map { store.openTab(url: try url($0), in: space) }
    }

    /// A tab with back/forward history, as one restored from the session file would have, put in
    /// the store's active space (or `space`) without selecting it.
    @discardableResult
    static func insertTab(url: URL, history: TabHistory?, in store: BrowserStore, space: Space? = nil) -> Tab {
        let space = space ?? store.activeSpace
        let tab = Tab(profileID: space.profileID, url: url, history: history)
        tab.owner = store
        store.insert(tab, into: space, after: nil)
        return tab
    }

    /// Gives a tab a page, as selecting it does in the running app. Chromium doesn't run under
    /// tests, so the page never loads anything; the tab simply counts as awake.
    @discardableResult
    static func wake(_ tab: Tab) -> ChromiumPage {
        let page = ChromiumPage(profilePath: nil)
        tab.attach(page)
        return page
    }

    /// A private defaults domain so tests don't depend on (or change) the user's settings.
    static func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "BaseTests-\(UUID().uuidString)"))
    }
}

extension Space {
    var tabURLs: [String] { tabs.map { $0.url?.absoluteString ?? "" } }
}

extension BrowserStore {
    var favoriteURLs: [String] { favorites.map { $0.url?.absoluteString ?? "" } }
}
