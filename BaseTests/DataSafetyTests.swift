import AppKit
import Foundation
import Testing
@testable import Base

/// The user's data must survive damaged files, version skew and the app's own clean-ups.
struct DataFileTests {
    private let folder = TestSupport.temporaryDirectory()

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func aMissingFileIsJustAFirstLaunch() {
        #expect(DataFile.load([String].self, from: folder.appending(path: "list.json")) == nil)
        #expect(files().isEmpty)
    }

    @Test func aDamagedFileIsSetAsideInsteadOfOverwritten() throws {
        let url = folder.appending(path: "list.json")
        try Data("{ not json".utf8).write(to: url)
        #expect(DataFile.load([String].self, from: url) == nil)
        // The original bytes are still there under another name; the next save can't destroy them.
        let kept = try #require(files().first { $0.hasPrefix("list.unreadable-") })
        #expect(try Data(contentsOf: folder.appending(path: kept)) == Data("{ not json".utf8))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aRejectedValueIsSetAsideToo() throws {
        let url = folder.appending(path: "list.json")
        try JSONEncoder().encode(["a"]).write(to: url)
        #expect(DataFile.load([String].self, from: url) { $0.count > 1 } == nil)
        #expect(files().contains { $0.hasPrefix("list.unreadable-") })
    }

    @Test func damagedBookmarksAreNotReplacedByAnEmptyList() throws {
        let url = folder.appending(path: "bookmarks.json")
        try Data("[{\"broken\":".utf8).write(to: url)
        let store = BookmarkStore(fileURL: url)
        #expect(store.isEmpty)
        store.add(url: try TestSupport.url("https://new.test/"), title: "New")
        #expect(files().contains { $0.hasPrefix("bookmarks.unreadable-") })
        #expect(BookmarkStore(fileURL: url).pages.map(\.bookmark.title) == ["New"])
    }

    @Test func bookmarkLookupsFollowEveryChange() throws {
        let store = BookmarkStore(fileURL: folder.appending(path: "bookmarks.json"))
        let page = try TestSupport.url("https://docs.test/guide")
        #expect(!store.contains(page))
        store.add(url: page, title: "Guide")
        #expect(store.contains(page))
        #expect(store.search(["guide"], limit: 5).count == 1)
        store.importFolder(named: "Imported", children: [.page("Other Guide", try TestSupport.url("https://other.test/guide"))])
        #expect(store.search(["guide"], limit: 5).count == 2)
        #expect(store.search(["guide"], limit: 1).count == 1)
        #expect(store.pages.map(\.folderPath) == ["", "Imported"])
        store.remove(url: page)
        #expect(!store.contains(page))
        #expect(store.search(["guide"], limit: 5).map(\.title) == ["Other Guide"])
    }
}

struct SessionSafetyTests {
    @Test func aSessionFromANewerVersionIsLeftAlone() throws {
        let folder = TestSupport.temporaryDirectory()
        let stateURL = folder.appending(path: "state.json")
        let newer = """
            {"version": \(AppStateRecord.currentVersion + 1), "futureField": true,
             "profiles": [{"id": "11111111-1111-1111-1111-111111111111", "name": "Personal"}],
             "spaces": [{"id": "22222222-2222-2222-2222-222222222222", "name": "Home", "icon": "house.fill", "colorHex": "#000000",
                         "profileID": "11111111-1111-1111-1111-111111111111", "pinned": [], "tabs": []}]}
            """
        try Data(newer.utf8).write(to: stateURL)

        let store = TestSupport.makeStore(stateURL: stateURL)
        #expect(store.spaces.map(\.name) == ["Personal"])
        store.saveNow()

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let kept = try #require(names.first { $0.hasPrefix("state.unreadable-") })
        #expect(try Data(contentsOf: folder.appending(path: kept)) == Data(newer.utf8))
    }

    @Test func theFirstSaveOfARunKeepsThePreviousSession() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let first = TestSupport.makeStore(stateURL: stateURL)
        try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: first)
        first.saveNow()
        // Nothing to back up on the very first save.
        #expect(!FileManager.default.fileExists(atPath: first.sessionWriter.backupURL.path))

        // Next run: everything gets closed, then saved twice.
        let second = TestSupport.makeStore(stateURL: stateURL)
        second.activeSpace.allTabs.forEach { second.close($0) }
        second.saveNow()
        second.openTab(url: try TestSupport.url("https://c.test/"))
        second.saveNow()

        let backup = try JSONDecoder().decode(AppStateRecord.self, from: Data(contentsOf: second.sessionWriter.backupURL))
        #expect(backup.spaces.first?.tabs.count == 2)
    }

    @Test func autosaveWritesInTheBackground() async throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        store.openTab(url: try TestSupport.url("https://a.test/"))
        // openTab scheduled a save; it lands about a second later without anyone asking.
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: stateURL.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try JSONDecoder().decode(AppStateRecord.self, from: Data(contentsOf: stateURL))
        #expect(saved.spaces.first?.tabs.map(\.url?.absoluteString) == ["https://a.test/"])
    }

    @Test func privateWindowsNeverSchedule() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = BrowserStore(stateURL: stateURL, isPrivate: true)
        store.openTab(url: try TestSupport.url("https://secret.test/"))
        #expect(store.saveTask == nil)
        store.saveNow()
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))
    }

    @Test func deletingASpaceKeepsItsTabsReopenable() throws {
        let store = TestSupport.makeStore()
        let home = store.activeSpace
        let work = store.addSpace(name: "Work")
        try TestSupport.openTabs(["https://one.test/", "https://two.test/"], in: store, space: work)
        var closed: [String] = []
        store.tabEventObservers.append { if case .closed(let tab) = $0 { closed.append(tab.url?.host() ?? "") } }

        store.deleteSpace(work)
        #expect(store.spaces.map(\.id) == [home.id])
        #expect(Set(closed) == ["one.test", "two.test"])
        #expect(Set(store.recentlyClosed.compactMap { $0.url?.host() }) == ["one.test", "two.test"])
    }

    @Test func anyRecentlyClosedTabCanBeReopened() throws {
        let store = TestSupport.makeStore()
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/", "https://c.test/"], in: store)
        tabs.forEach { store.close($0) }
        let middle = try #require(store.recentlyClosed.first { $0.url?.host() == "b.test" })
        store.reopen(middle)
        #expect(store.selectedTab?.url?.host() == "b.test")
        #expect(store.recentlyClosed.compactMap { $0.url?.host() } == ["c.test", "a.test"])
        // Reopening the same record twice does nothing the second time.
        store.reopen(middle)
        #expect(store.activeSpace.tabs.count == 1)
    }

    @Test func movingATabKeepsItsHistory() throws {
        let store = TestSupport.makeStore()
        let tab = store.openTab(url: try TestSupport.url("https://a.test/"))
        tab.pendingInteractionState = Data([9, 9])
        tab.title = "Page A"
        let work = store.addSpace(name: "Work")
        store.move(tab, to: work)
        let moved = try #require(work.tabs.first)
        #expect(moved.pendingInteractionState == Data([9, 9]))
        #expect(moved.title == "Page A")
    }

    @Test func timeBeforeLaunchDoesNotCountTowardsArchiving() throws {
        let store = TestSupport.makeStore()
        let defaults = try TestSupport.makeDefaults()
        defaults.set(12, forKey: DefaultsKey.archiveAfterHours)
        let tabs = try TestSupport.openTabs(["https://weekend.test/", "https://selected.test/"], in: store)
        // Last used three days ago, but Base was only started just now.
        tabs[0].lastActiveAt = Date.now.addingTimeInterval(-72 * 3600)

        store.runMaintenance(now: Date.now.addingTimeInterval(60), defaults: defaults)
        #expect(store.activeSpace.tabs.count == 2)
        store.runMaintenance(now: Date.now.addingTimeInterval(13 * 3600), defaults: defaults)
        #expect(store.activeSpace.tabURLs == ["https://selected.test/"])
        #expect(store.recentlyClosed.map { $0.url?.host() } == ["weekend.test"])
    }
}

struct HistorySafetyTests {
    private let history = HistoryStore(databaseURL: TestSupport.temporaryDirectory().appending(path: "history.sqlite"))
    private let profile = UUID()

    @Test func signInDetailsNeverReachHistory() throws {
        #expect(HistoryStore.storable(try TestSupport.url("https://user:secret@site.test/path?q=1"))?.absoluteString == "https://site.test/path?q=1")
        #expect(HistoryStore.storable(try TestSupport.url("https://site.test/"))?.absoluteString == "https://site.test/")
        #expect(HistoryStore.storable(try TestSupport.url("about:blank")) == nil)

        history.record(url: try TestSupport.url("https://user:secret@site.test/account"), title: "Account", profileID: profile)
        #expect(history.search("", profileID: profile).map(\.url.absoluteString) == ["https://site.test/account"])
    }

    @Test func aCancelledSearchIsSkipped() async throws {
        history.record(url: try TestSupport.url("https://site.test/"), title: "Site", profileID: profile)
        let task = Task { [history, profile] in await history.results(matching: "site", profileID: profile) }
        task.cancel()
        // Skipped or finished, it must return rather than hang; uncancelled searches still work.
        _ = await task.value
        #expect(await history.results(matching: "site", profileID: profile).count == 1)
    }

    @Test func theStoreReopensAfterBeingFlushed() throws {
        history.record(url: try TestSupport.url("https://one.test/"), title: "One", profileID: profile)
        history.flush()
        history.record(url: try TestSupport.url("https://two.test/"), title: "Two", profileID: profile)
        #expect(Set(history.search("", profileID: profile).compactMap { $0.url.host() }) == ["one.test", "two.test"])
    }

    @Test func clearingAProfileLeavesNoRowsBehind() throws {
        let other = UUID()
        history.record(url: try TestSupport.url("https://gone.test/"), title: "Gone", profileID: profile)
        history.record(url: try TestSupport.url("https://kept.test/"), title: "Kept", profileID: other)
        history.clear(profileID: profile)
        #expect(history.search("", profileID: profile).isEmpty)
        #expect(history.search("", profileID: other).count == 1)
    }

    @Test func zoomLevelsAreForgottenWithHistory() throws {
        let zoom = ZoomStore(defaults: try TestSupport.makeDefaults())
        let url = try TestSupport.url("https://big.test/")
        zoom.setZoom(1.5, for: url)
        #expect(zoom.zoom(for: url) == 1.5)
        zoom.removeAll()
        #expect(zoom.zoom(for: url) == 1)
    }
}

struct FaviconTests {
    private func png(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test func iconsAreOnlyFetchedFromTheWeb() throws {
        #expect(FaviconLoader.isFetchable(try TestSupport.url("https://site.test/favicon.ico")))
        #expect(!FaviconLoader.isFetchable(try TestSupport.url("file:///etc/passwd")))
        #expect(!FaviconLoader.isFetchable(try TestSupport.url("data:image/png;base64,AAAA")))
        #expect(!FaviconLoader.isFetchable(try TestSupport.url("ftp://site.test/icon.png")))
    }

    @Test func oneIconPerSiteAndScheme() throws {
        #expect(FaviconLoader.key(for: try TestSupport.url("https://Site.test/a/b?c")) == "https://site.test")
        #expect(FaviconLoader.key(for: try TestSupport.url("http://site.test/")) == "http://site.test")
        #expect(FaviconLoader.key(for: try TestSupport.url("https://site.test:8443/")) == "https://site.test:8443")
        #expect(FaviconLoader.key(for: try TestSupport.url("file:///Users/me/page.html")) == nil)
        #expect(FaviconLoader.key(for: nil) == nil)
    }

    @Test func bigIconsAreShrunkAndGarbageIsRejected() throws {
        let thumbnail = try #require(FaviconLoader.thumbnail(from: try png(width: 512, height: 512)))
        let bitmap = try #require(thumbnail.representations.first as? NSBitmapImageRep)
        #expect(bitmap.pixelsWide == FaviconLoader.pixelSize)
        #expect(bitmap.pixelsHigh == FaviconLoader.pixelSize)
        #expect(FaviconLoader.thumbnail(from: Data("<html>not an icon</html>".utf8)) == nil)
        #expect(FaviconLoader.thumbnail(from: Data(count: FaviconLoader.maxBytes + 1)) == nil)
    }

    @Test func nothingIsKnownUntilFetchedAndForgettingIsTotal() throws {
        let folder = TestSupport.temporaryDirectory().appending(path: "Favicons", directoryHint: .isDirectory)
        let loader = FaviconLoader(directory: folder)
        #expect(loader.cached(for: try TestSupport.url("https://site.test/")) == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        loader.removeAll()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

struct DownloadSafetyTests {
    @Test func downloadsAreMarkedAsComingFromTheInternet() throws {
        var file = TestSupport.temporaryDirectory().appending(path: "tool.command")
        try Data("#!/bin/sh\n".utf8).write(to: file)
        DownloadManager.quarantine(file, source: try TestSupport.url("https://site.test/tool.command"))
        file.removeAllCachedResourceValues()
        let values = try file.resourceValues(forKeys: [.quarantinePropertiesKey])
        let properties = try #require(values.quarantineProperties)
        #expect(properties[kLSQuarantineAgentNameKey as String] as? String == "Base")
        #expect(properties[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeWebDownload as String)
    }
}

struct ImportHardeningTests {
    @Test func safariCookieFileWithAnImpossiblePageCountIsRejectedAtOnce() {
        // "cook" + a page count of four billion, then nothing.
        let data = Data("cook".utf8) + Data([0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: CookieImportError.self) { try SafariBinaryCookies.parse(data) }
    }

    @Test func arcSidebarThatRefersToItselfDoesNotLoopOrExplode() throws {
        // "loop" contains itself; "wide" lists the same folder many times, each listing it again.
        let repeated = Array(repeating: "\"wide\"", count: 30).joined(separator: ",")
        let json = """
        {"sidebar": {"containers": [{
          "spaces": ["s1", {"id": "s1", "title": "Work", "containerIDs": ["pinned", "p1"]}],
          "items": [
            "p1", {"id": "p1", "childrenIds": ["loop", "wide", "t1"], "data": {"itemContainer": {}}},
            "loop", {"id": "loop", "title": "Loop", "childrenIds": ["loop", "p1"], "data": {"list": {}}},
            "wide", {"id": "wide", "title": "Wide", "childrenIds": [\(repeated)], "data": {"list": {}}},
            "t1", {"id": "t1", "childrenIds": [], "title": "Real", "data": {"tab": {"savedURL": "https://real.test/"}}}
          ]}]}}
        """
        let bookmarks = try ArcSidebarReader.read(Data(json.utf8))
        #expect(Bookmark.cleaned(bookmarks).first?.pageCount == 1)
    }

    @Test func aQueryThatNeverEndsIsStopped() throws {
        let url = TestSupport.temporaryDirectory().appending(path: "trap.sqlite")
        try SQLiteFixture.write(to: url, "CREATE TABLE t(x INTEGER);")
        let database = try SQLiteDatabase(url: url, timeLimit: 0.2)
        let endless = "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT count(*) FROM n"
        #expect(throws: CookieImportError.self) { try database.query(endless) { _ in } }
    }

    @Test func leftoverCopiesOfOtherBrowsersDataAreSweptUp() throws {
        let folder = TestSupport.temporaryDirectory()
        let leftover = folder.appending(path: TemporaryCopy.prefix + "abc", directoryHint: .isDirectory)
        let unrelated = folder.appending(path: "keep-me", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        TemporaryCopy.removeLeftovers(in: folder)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func downloadedExtensionsMayNotContainLinks() throws {
        let root = TestSupport.temporaryDirectory()
        try Data("{}".utf8).write(to: root.appending(path: "manifest.json"))
        try ExtensionInstaller.validate(root)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "secrets"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.validate(root) }
    }

    @Test func keychainRefusalsSayWhatToDo() {
        // The test host is the app as built: nothing replaced its files.
        #expect(CodeIntegrity.isIntact)
        let changed = CookieImportError.appChangedWhileRunning.localizedDescription
        #expect(changed.contains("Quit and reopen Base"))
        let refused = CookieImportError.keychainRefused(service: "Arc Safe Storage").localizedDescription
        #expect(refused.contains("Arc Safe Storage") && refused.contains("without asking"))
        // Only a real "Deny" tells the user to choose Allow next time.
        #expect(CookieImportError.keychainDenied(service: "Arc Safe Storage").localizedDescription.contains("choose “Allow”"))
    }

    @Test func profileFolderIsPrivateToTheUser() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: AppPaths.supportDirectory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
    }
}
