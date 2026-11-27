import Foundation
import Testing
@testable import Base

/// Bookmarks: adding, removing, importing a folder, and surviving a restart.
struct BookmarkStoreTests {
    private let fileURL = TestSupport.temporaryDirectory().appending(path: "bookmarks.json")
    private var store: BookmarkStore { BookmarkStore(fileURL: fileURL) }

    private func page(_ title: String, _ address: String) throws -> Bookmark {
        .page(title, try TestSupport.url(address))
    }

    @Test func togglingAddsThenRemoves() throws {
        let store = store
        let url = try TestSupport.url("https://example.com/")
        #expect(store.toggle(url: url, title: "  Example  "))
        #expect(store.contains(url))
        #expect(store.roots.map(\.title) == ["Example"])
        // The same page with or without the trailing slash is one bookmark.
        #expect(store.contains(try TestSupport.url("https://example.com")))
        store.add(url: try TestSupport.url("https://example.com"), title: "Again")
        #expect(store.roots.count == 1)

        #expect(!store.toggle(url: url, title: "Example"))
        #expect(store.isEmpty)
    }

    @Test func changesAreSavedAndReloaded() throws {
        let first = store
        first.add(url: try TestSupport.url("https://a.test/"), title: "A")
        first.importFolder(named: "Imported from Test", children: [.folder("Work", [try page("B", "https://b.test/")])])

        let reloaded = store
        #expect(reloaded.roots == first.roots)
        #expect(reloaded.pages.map(\.folderPath) == ["", "Imported from Test › Work"])
    }

    @Test func aMissingOrDamagedFileStartsEmpty() throws {
        #expect(store.isEmpty)
        try Data("not json".utf8).write(to: fileURL)
        #expect(store.isEmpty)
    }

    @Test func importingAgainReplacesTheFolderInsteadOfDuplicating() throws {
        let store = store
        store.add(url: try TestSupport.url("https://mine.test/"), title: "Mine")
        #expect(store.importFolder(named: "Imported from Chrome", children: [try page("A", "https://a.test/"), try page("B", "https://b.test/")]) == 2)
        #expect(store.importFolder(named: "Imported from Chrome", children: [try page("C", "https://c.test/")]) == 1)
        #expect(store.roots.map(\.title) == ["Mine", "Imported from Chrome"])
        #expect(store.pages.map(\.bookmark.title) == ["Mine", "C"])
        // Another browser gets its own folder.
        store.importFolder(named: "Imported from Safari", children: [try page("S", "https://s.test/")])
        #expect(store.roots.count == 3)
    }

    @Test func importsKeepOnlyWebPagesAndDropEmptyFolders() throws {
        let store = store
        let count = store.importFolder(named: "Imported", children: [
            try page("  Padded  ", "https://ok.test/"),
            try page("Script", "javascript:alert(1)"),
            try page("Settings", "chrome://settings"),
            .folder("Empty", []),
            .folder("Only junk", [try page("About", "about:blank")]),
            .folder("Deep", [.folder("Deeper", [try page("File", "file:///tmp/a.html")])]),
        ])
        #expect(count == 2)
        #expect(store.pages.map(\.bookmark.title) == ["Padded", "File"])
        #expect(store.pages.map(\.folderPath) == ["Imported", "Imported › Deep › Deeper"])

        #expect(store.importFolder(named: "Nothing", children: [try page("Script", "javascript:void(0)")]) == 0)
        #expect(!store.roots.contains { $0.title == "Nothing" })
    }

    @Test func importingNothingKeepsAnEarlierImport() throws {
        let store = store
        store.importFolder(named: "Imported from Chrome", children: [try page("A", "https://a.test/")])
        // The browser's bookmarks file had gone, say: nothing came in this time.
        #expect(store.importFolder(named: "Imported from Chrome", children: []) == 0)
        #expect(store.pages.map(\.bookmark.title) == ["A"])
    }

    @Test func removingReachesIntoFolders() throws {
        let store = store
        store.importFolder(named: "Imported", children: [
            try page("A", "https://a.test/"),
            .folder("Work", [try page("A again", "https://a.test"), try page("B", "https://b.test/")]),
        ])
        store.remove(url: try TestSupport.url("https://a.test/"))
        #expect(store.pages.map(\.bookmark.title) == ["B"])

        let id = try #require(store.pages.first?.id)
        store.remove(ids: [id])
        #expect(store.pages.isEmpty)
        store.removeAll()
        #expect(store.isEmpty)
    }

    @Test func searchMatchesEveryWordAndListsEachPageOnce() throws {
        let store = store
        store.importFolder(named: "Imported", children: [
            try page("Swift Documentation", "https://docs.swift.test/"),
            try page("Swift Docs (duplicate)", "https://docs.swift.test"),
            try page("Rust Book", "https://rust.test/book"),
        ])
        #expect(store.search(["swift"], limit: 5).map(\.title) == ["Swift Documentation"])
        #expect(store.search(["rust", "book"], limit: 5).count == 1)
        #expect(store.search(["swift", "rust"], limit: 5).isEmpty)
        #expect(store.search([], limit: 5).isEmpty)
        #expect(store.search(["test"], limit: 1).count == 1)
    }

    @Test func storesBuiltForTestsDoNotShareBookmarks() throws {
        let one = TestSupport.makeStore()
        let two = TestSupport.makeStore()
        one.bookmarks.add(url: try TestSupport.url("https://a.test/"), title: "A")
        #expect(two.bookmarks.isEmpty)
        #expect(one.bookmarks !== BookmarkStore.shared)
    }
}

/// Reading other browsers' bookmark files.
struct BookmarkReaderTests {
    private func titles(_ bookmarks: [Bookmark], indent: String = "") -> [String] {
        bookmarks.flatMap { bookmark in
            [indent + (bookmark.isFolder ? "[\(bookmark.title)]" : bookmark.title)] + titles(bookmark.children, indent: indent + "  ")
        }
    }

    @Test func chromiumBookmarksFile() throws {
        let json = """
        {"roots": {
          "bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
            {"type": "url", "name": "Example", "url": "https://example.com/"},
            {"type": "folder", "name": "Work", "children": [{"type": "url", "name": "Docs", "url": "https://docs.test/"}]}
          ]},
          "other": {"type": "folder", "name": "Other", "children": [{"type": "url", "name": "Later", "url": "https://later.test/"}]},
          "synced": {"type": "folder", "name": "Mobile", "children": []}
        }, "version": 1}
        """
        let bookmarks = try ChromiumBookmarkReader.read(Data(json.utf8))
        #expect(titles(bookmarks) == ["Example", "[Work]", "  Docs", "[Other Bookmarks]", "  Later"])
        #expect(bookmarks[0].url?.absoluteString == "https://example.com/")
    }

    @Test func arcPinnedTabsBecomeAFolderPerSpace() throws {
        let json = """
        {"sidebar": {"containers": [{"global": {}}, {
          "topAppsContainerIDs": [{"default": {}}, "top"],
          "spaces": ["s1", {"id": "s1", "title": "Work", "containerIDs": ["unpinned", "u1", "pinned", "p1"]},
                     "s2", {"id": "s2", "containerIDs": ["pinned", "p2", "unpinned", "u2"]}],
          "items": [
            "top", {"id": "top", "childrenIds": ["fav"], "data": {"itemContainer": {}}},
            "fav", {"id": "fav", "parentID": "top", "childrenIds": [], "title": null, "data": {"tab": {"savedURL": "https://mail.test/", "savedTitle": "Mail"}}},
            "p1", {"id": "p1", "childrenIds": ["t1", "f1"], "data": {"itemContainer": {}}},
            "t1", {"id": "t1", "childrenIds": [], "title": "Renamed", "data": {"tab": {"savedURL": "https://one.test/", "savedTitle": "One"}}},
            "f1", {"id": "f1", "childrenIds": ["t2"], "title": "Project", "data": {"list": {}}},
            "t2", {"id": "t2", "childrenIds": [], "title": null, "data": {"tab": {"savedURL": "https://two.test/", "savedTitle": "Two"}}},
            "u1", {"id": "u1", "childrenIds": ["t3"], "data": {"itemContainer": {}}},
            "t3", {"id": "t3", "childrenIds": [], "title": null, "data": {"tab": {"savedURL": "https://unpinned.test/", "savedTitle": "Today"}}},
            "p2", {"id": "p2", "childrenIds": [], "data": {"itemContainer": {}}}
          ]}]}}
        """
        let bookmarks = try ArcSidebarReader.read(Data(json.utf8))
        // Unpinned ("today") tabs are not bookmarks; a space with nothing pinned is left out.
        #expect(titles(bookmarks) == ["[Favorites]", "  Mail", "[Work]", "  Renamed", "  [Project]", "    Two"])
    }

    @Test func safariBookmarksPlist() throws {
        func leaf(_ title: String, _ url: String) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": url, "URIDictionary": ["title": title]]
        }
        func list(_ title: String, _ children: [[String: Any]]) -> [String: Any] {
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": title, "Children": children]
        }
        let root = list("", [
            ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
            list("BookmarksBar", [leaf("Apple", "https://apple.test/")]),
            list("BookmarksMenu", [list("Recipes", [leaf("Bread", "https://bread.test/")])]),
            list("com.apple.ReadingList", [leaf("Long read", "https://long.test/")]),
        ])
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let bookmarks = try SafariBookmarkReader.read(data)
        #expect(titles(bookmarks) == ["Apple", "[Bookmarks Menu]", "  [Recipes]", "    Bread", "[Reading List]", "  Long read"])
    }

    @Test func firefoxPlacesDatabase() throws {
        let url = TestSupport.temporaryDirectory().appending(path: "places.sqlite")
        try SQLiteFixture.write(to: url, """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_date INTEGER, hidden INTEGER DEFAULT 0);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER, title TEXT);
            INSERT INTO moz_places VALUES (1, 'https://moz.test/', 'Mozilla', 3, 1700000000000000, 0), (2, 'https://docs.test/', 'Docs', 0, NULL, 0),
                                          (3, 'place:sort=8', 'Most Visited', 0, NULL, 0);
            INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, 0, ''), (2, 2, NULL, 1, 0, 'menu'), (3, 2, NULL, 1, 1, 'toolbar'), (4, 2, NULL, 1, 2, 'unfiled'),
                                             (5, 1, 1, 3, 0, 'Mozilla'), (6, 3, NULL, 3, 1, NULL), (7, 2, NULL, 2, 0, 'Reading'), (8, 1, 2, 7, 0, 'Docs'),
                                             (9, 1, 3, 2, 1, 'Most Visited'), (10, 2, NULL, 1, 3, 'tags'), (11, 2, NULL, 10, 0, 'reading'),
                                             (12, 1, 2, 11, 0, NULL);
            """)
        let bookmarks = try FirefoxBookmarkReader.read(databaseAt: url)
        // Tags label bookmarks kept elsewhere: they don't come in as a folder of copies.
        #expect(titles(Bookmark.cleaned(bookmarks)) == ["Mozilla", "[Bookmarks Menu]", "  [Reading]", "    Docs"])
    }

    @Test(arguments: ["", "{}", "[1, 2]", "not json at all"])
    func damagedFilesAreReportedNotCrashed(text: String) throws {
        #expect(throws: CookieImportError.self) { try ChromiumBookmarkReader.read(Data(text.utf8)) }
        #expect(throws: CookieImportError.self) { try ArcSidebarReader.read(Data(text.utf8)) }
        // "{}" happens to be a valid (old-style) property list: an empty one, so no bookmarks.
        if text == "{}" {
            #expect(try SafariBookmarkReader.read(Data(text.utf8)).isEmpty)
        } else {
            #expect(throws: CookieImportError.self) { try SafariBookmarkReader.read(Data(text.utf8)) }
        }
    }

    @Test func foldersAreNamedAfterTheBrowserAndProfile() {
        let file = URL(fileURLWithPath: "/tmp/Chrome/Profile 1/Network/Cookies")
        let work = CookieSource(browserName: "Chrome", profileName: "Work", cookieFile: file, format: .firefox)
        let main = CookieSource(browserName: "Chrome", profileName: "Default", cookieFile: file, format: .firefox)
        #expect(BrowserImporter.folderName(for: work) == "Imported from Chrome (Work)")
        #expect(BrowserImporter.folderName(for: main) == "Imported from Chrome")
        #expect(work.profileDirectory.path == "/tmp/Chrome/Profile 1")
        #expect(CookieSource.profileDirectory(forCookieFile: URL(fileURLWithPath: "/tmp/ff/abc.default/cookies.sqlite")).path == "/tmp/ff/abc.default")
    }
}

/// Reading other browsers' history, and merging it into ours.
struct HistoryImportTests {
    private let directory = TestSupport.temporaryDirectory()

    @Test func chromiumHistoryNewestFirstWithoutHiddenRows() throws {
        let url = directory.appending(path: "History")
        // 13_300_000_000_000_000 µs after 1601 is in 2022.
        try SQLiteFixture.write(to: url, """
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES (1, 'https://old.test/', 'Old', 2, 13300000000000000, 0), (2, 'https://new.test/', 'New', 7, 13300000100000000, 0),
                                    (3, 'https://hidden.test/', 'Hidden', 1, 13300000200000000, 1), (4, 'https://never.test/', 'Never', 0, 0, 0);
            """)
        let visits = try ChromiumHistoryReader.read(databaseAt: url, limit: 10)
        #expect(visits.map(\.url.absoluteString) == ["https://new.test/", "https://old.test/"])
        #expect(visits[0].visitCount == 7)
        #expect(visits[0].title == "New")
        #expect(visits[0].lastVisitedAt.timeIntervalSince(visits[1].lastVisitedAt) == 100)
        #expect(try ChromiumHistoryReader.read(databaseAt: url, limit: 1).count == 1)
    }

    @Test func firefoxHistory() throws {
        let url = directory.appending(path: "places.sqlite")
        try SQLiteFixture.write(to: url, """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_date INTEGER, hidden INTEGER DEFAULT 0);
            INSERT INTO moz_places VALUES (1, 'https://moz.test/', NULL, 3, 1700000000000000, 0), (2, 'https://bookmark-only.test/', 'Never visited', 0, NULL, 0);
            """)
        let visits = try FirefoxHistoryReader.read(databaseAt: url, limit: 10)
        #expect(visits == [ImportedVisit(url: try TestSupport.url("https://moz.test/"), title: "", visitCount: 3, lastVisitedAt: Date(timeIntervalSince1970: 1_700_000_000))])
    }

    @Test func safariHistoryUsesTheLatestVisitAndItsTitle() throws {
        let url = directory.appending(path: "History.db")
        try SQLiteFixture.write(to: url, """
            CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
            CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);
            INSERT INTO history_items VALUES (1, 'https://apple.test/', 2), (2, 'https://orphan.test/', 1);
            INSERT INTO history_visits VALUES (1, 1, 700000000.5, 'Old title'), (2, 1, 700000100.5, 'New title');
            """)
        let visits = try SafariHistoryReader.read(databaseAt: url, limit: 10)
        #expect(visits.count == 1)
        #expect(visits[0].title == "New title")
        #expect(visits[0].lastVisitedAt == Date(timeIntervalSinceReferenceDate: 700_000_100.5))
    }

    @Test func importedVisitsMergeWithoutDoubleCounting() async throws {
        let history = HistoryStore(databaseURL: directory.appending(path: "history.sqlite"))
        let profile = UUID()
        let page = try TestSupport.url("https://a.test/")
        history.record(url: page, title: "Mine", profileID: profile)

        let old = Date(timeIntervalSince1970: 1_000_000)
        let visits = [
            ImportedVisit(url: page, title: "Theirs", visitCount: 9, lastVisitedAt: old),
            ImportedVisit(url: try TestSupport.url("https://b.test/"), title: "B", visitCount: 0, lastVisitedAt: old),
            ImportedVisit(url: try TestSupport.url("chrome://settings"), title: "Settings", visitCount: 5, lastVisitedAt: old),
        ]
        await history.importVisits(visits, profileID: profile)
        await history.importVisits(visits, profileID: profile) // importing twice changes nothing

        let entries = history.search("", profileID: profile)
        #expect(entries.map(\.url.absoluteString) == ["https://a.test/", "https://b.test/"])
        let first = try #require(entries.first)
        #expect(first.visitCount == 9)
        #expect(first.title == "Mine") // a title we already had is kept
        #expect(first.lastVisitedAt > old) // and so is the more recent visit
        #expect(entries[1].visitCount == 1)
        #expect(history.search("", profileID: UUID()).isEmpty)
    }
}

/// The import screen's model, run against a made-up Chromium profile on disk.
struct BrowserImportModelTests {
    @Test func importsBookmarksAndHistoryAndReportsEachPart() async throws {
        let profileDirectory = TestSupport.temporaryDirectory().appending(path: "Default", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        let bookmarks = #"{"roots": {"bookmark_bar": {"children": [{"type": "url", "name": "Example", "url": "https://example.com/"}]}}}"#
        try Data(bookmarks.utf8).write(to: profileDirectory.appending(path: "Bookmarks"))
        try SQLiteFixture.write(to: profileDirectory.appending(path: "History"), """
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES (1, 'https://visited.test/', 'Visited', 4, 13300000000000000, 0);
            """)
        let source = CookieSource(
            browserID: "chrome", browserName: "Chrome", profileName: "Default",
            cookieFile: profileDirectory.appending(path: "Cookies"), format: .chromium(keychainService: "unused")
        )

        let store = TestSupport.makeStore()
        let history = HistoryStore(databaseURL: TestSupport.temporaryDirectory().appending(path: "history.sqlite"))
        let model = BrowserImportModel()
        model.browsers = [DiscoveredBrowser(descriptor: BrowserDescriptor.all[0], profiles: [source])]
        model.selectedSourceID = source.id
        model.targetProfileID = store.activeSpace.profileID
        #expect(model.canImport)
        #expect(!model.importedSomething)

        model.kinds = [.bookmarks, .history]
        await model.run(in: store, history: history)

        #expect(model.statuses[.bookmarks] == .done("1 bookmark"))
        #expect(model.statuses[.history] == .done("1 page"))
        #expect(model.statuses[.cookies] == nil)
        #expect(model.importedSomething)
        #expect(!model.isRunning)
        #expect(store.bookmarks.pages.map(\.folderPath) == ["Imported from Chrome"])
        #expect(history.search("", profileID: store.activeSpace.profileID).map(\.url.absoluteString) == ["https://visited.test/"])

        // The cookie file doesn't exist: that part fails by itself and says why.
        model.kinds = [.cookies]
        await model.run(in: store, history: history)
        guard case .failed(let message, let needsAccess) = model.statuses[.cookies] else {
            Issue.record("a missing cookie database should be reported")
            return
        }
        #expect(message.contains("Nothing to import"))
        #expect(!needsAccess)
        #expect(!model.importedSomething)
    }

    @Test func aProfileWithNothingSaysSo() async throws {
        let empty = TestSupport.temporaryDirectory()
        let source = CookieSource(
            browserName: "Brave", profileName: "Default", cookieFile: empty.appending(path: "Cookies"), format: .chromium(keychainService: "unused")
        )
        let model = BrowserImportModel()
        model.browsers = [DiscoveredBrowser(descriptor: BrowserDescriptor.all[0], profiles: [source])]
        model.selectedSourceID = source.id
        let store = TestSupport.makeStore()
        model.targetProfileID = store.activeSpace.profileID
        model.kinds = [.bookmarks, .history]
        await model.run(in: store, history: HistoryStore(databaseURL: empty.appending(path: "history.sqlite")))
        #expect(model.statuses[.bookmarks] == .nothing("No bookmarks found"))
        #expect(model.statuses[.history] == .nothing("No history found"))
        #expect(store.bookmarks.isEmpty)
    }

    @Test func nothingRunsWithoutASourceOrAKind() {
        let model = BrowserImportModel()
        #expect(!model.canImport)
        model.targetProfileID = UUID()
        #expect(!model.canImport)
    }
}

/// When the setup assistant opens by itself.
struct SetupTests {
    @Test func opensOnlyOnAFirstRealLaunch() throws {
        let defaults = try TestSupport.makeDefaults()
        let store = TestSupport.makeStore()
        store.presentSetupIfFirstRun(defaults: defaults, isTestRun: true)
        #expect(!store.isSetupPresented)

        store.presentSetupIfFirstRun(defaults: defaults, isTestRun: false)
        #expect(store.isSetupPresented)

        store.isSetupPresented = false
        defaults.set(true, forKey: DefaultsKey.setupCompleted)
        store.presentSetupIfFirstRun(defaults: defaults, isTestRun: false)
        #expect(!store.isSetupPresented)
    }

    @Test func neverOpensInAPrivateWindow() throws {
        let store = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        store.presentSetupIfFirstRun(defaults: try TestSupport.makeDefaults(), isTestRun: false)
        #expect(!store.isSetupPresented)
    }
}

struct ImportPolishTests {
    @Test func countsAreSpelledOutWithSeparators() {
        #expect(BrowserImportModel.counted(1, "page") == "1 page")
        #expect(BrowserImportModel.counted(0, "cookie") == "0 cookies")
        #expect(BrowserImportModel.counted(20_000, "page") == "\(20_000.formatted()) pages")
    }

    /// Arc keeps an internal "__ARC_SYSTEM_PROFILE" next to the real ones; it has nothing worth importing.
    @Test func internalChromiumProfilesAreNotOffered() throws {
        let root = TestSupport.temporaryDirectory().appending(path: "User Data", directoryHint: .isDirectory)
        for directory in ["Default", "Profile 1", "Profile 2"] {
            let folder = root.appending(path: directory, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appending(path: "Cookies"))
        }
        let state = #"{"profile": {"info_cache": {"Default": {"name": "Me"}, "Profile 1": {"name": "__ARC_SYSTEM_PROFILE"}, "Profile 2": {"name": "Work"}}}}"#
        try Data(state.utf8).write(to: root.appending(path: "Local State"))

        #expect(BrowserDiscovery().chromiumProfiles(root: root).map(\.name) == ["Me", "Work"])
        #expect(BrowserDiscovery.isInternalProfile(directory: "System Profile", name: nil))
        #expect(!BrowserDiscovery.isInternalProfile(directory: "Profile 3", name: nil))
    }
}
