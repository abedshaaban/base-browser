import Foundation
import Testing
@testable import Base

/// Error pages: which failures get one, and what it says.
struct PageLoadErrorTests {
    private func urlError(_ code: Int, failing: String? = nil) throws -> NSError {
        var info: [String: Any] = [:]
        if let failing { info[NSURLErrorFailingURLErrorKey] = try TestSupport.url(failing) }
        return NSError(domain: NSURLErrorDomain, code: code, userInfo: info)
    }

    @Test(arguments: [
        (NSURLErrorNotConnectedToInternet, PageLoadError.Kind.offline),
        (NSURLErrorNetworkConnectionLost, .offline),
        (NSURLErrorCannotFindHost, .hostNotFound),
        (NSURLErrorDNSLookupFailed, .hostNotFound),
        (NSURLErrorCannotConnectToHost, .cannotConnect),
        (NSURLErrorTimedOut, .timedOut),
        (NSURLErrorServerCertificateUntrusted, .insecure),
        (NSURLErrorServerCertificateHasBadDate, .insecure),
        (NSURLErrorSecureConnectionFailed, .insecure),
        (NSURLErrorUnsupportedURL, .invalidAddress),
        (NSURLErrorHTTPTooManyRedirects, .tooManyRedirects),
        (NSURLErrorFileDoesNotExist, .fileMissing),
        (NSURLErrorBadServerResponse, .other),
    ])
    func classifiesNetworkErrors(code: Int, kind: PageLoadError.Kind) throws {
        let error = try #require(PageLoadError(error: try urlError(code), url: try TestSupport.url("https://shop.test/cart")))
        #expect(error.kind == kind)
        #expect(!error.title.isEmpty)
        #expect(!error.message.isEmpty)
        #expect(error.detail == "NSURLErrorDomain \(code)")
    }

    /// These are not failures: showing an error page for them would hide a working page.
    @Test func cancelledLoadsAndDownloadsAreNotErrors() throws {
        let page = try TestSupport.url("https://a.test/")
        #expect(PageLoadError(error: try urlError(NSURLErrorCancelled), url: page) == nil)
        #expect(PageLoadError(error: NSError(domain: "WebKitErrorDomain", code: 102), url: page) == nil)
        #expect(PageLoadError(error: NSError(domain: "WebKitErrorDomain", code: 204), url: page) == nil)
        #expect(PageLoadError(error: NSError(domain: "WebKitErrorDomain", code: 101), url: page)?.kind == .other)
    }

    @Test func retryTargetsTheAddressThatActuallyFailed() throws {
        let typed = try TestSupport.url("https://a.test/")
        let redirected = try urlError(NSURLErrorCannotFindHost, failing: "https://login.b.test/start")
        let error = try #require(PageLoadError(error: redirected, url: typed))
        #expect(error.url?.absoluteString == "https://login.b.test/start")
        #expect(error.title.contains("login.b.test"))

        let noInfo = try #require(PageLoadError(error: try urlError(NSURLErrorTimedOut), url: typed))
        #expect(noInfo.url == typed)
    }

    @Test func certificateProblemsWarnAboutPasswords() throws {
        let error = try #require(PageLoadError(error: try urlError(NSURLErrorServerCertificateUntrusted), url: try TestSupport.url("https://bank.test/")))
        #expect(error.title == "This connection isn’t private")
        #expect(error.message.contains("bank.test"))
        #expect(error.message.contains("passwords"))
    }

    @Test func crashedPageOffersReload() throws {
        let error = PageLoadError.crashed(url: try TestSupport.url("https://a.test/"))
        #expect(error.kind == .crashed)
        #expect(error.url?.host() == "a.test")
    }
}

/// Error state and the address-field security icon on a tab (no web view involved).
struct TabPageStateTests {
    private func tab(_ string: String?) throws -> Tab {
        Tab(profileID: UUID(), url: try string.map(TestSupport.url))
    }

    @Test(arguments: [
        ("https://example.com/", PageSecurity.secure),
        ("http://example.com/", .notSecure),
        ("http://localhost:3000/", .local),
        ("http://127.0.0.1:8080/", .local),
        ("file:///tmp/page.html", .local),
        ("about:blank", .local),
        ("data:text/html,hi", .unknown),
    ])
    func securityFollowsTheAddress(address: String, expected: PageSecurity) throws {
        #expect(try tab(address).security == expected)
    }

    @Test func emptyTabHasNoSecurityState() throws {
        #expect(try tab(nil).security == .unknown)
        #expect(PageSecurity.unknown.symbol == nil)
        #expect(PageSecurity.secure.symbol == "lock.fill")
    }

    @Test func secureLockIsWithdrawnWhenSomethingIsWrong() throws {
        let page = try tab("https://bank.test/")
        page.hasMixedContent = true
        #expect(page.security == .notSecure)

        page.hasMixedContent = false
        let untrusted = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)
        page.loadError = PageLoadError(error: untrusted, url: page.url)
        #expect(page.security == .notSecure)

        // A page that never loaded shows no lock at all.
        page.loadError = PageLoadError(error: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), url: page.url)
        #expect(page.security == .unknown)
    }

    @Test func retryingOrNavigatingClearsTheErrorPage() throws {
        let page = try tab("https://a.test/")
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        page.loadError = PageLoadError(error: offline, url: page.url)
        page.retryAfterError()
        #expect(page.loadError == nil)

        page.loadError = PageLoadError(error: offline, url: page.url)
        page.load(try TestSupport.url("https://b.test/"))
        #expect(page.loadError == nil)
        #expect(page.url?.host() == "b.test")

        page.loadError = .crashed(url: page.url)
        page.dismissError()
        #expect(page.loadError == nil)
    }
}

/// Links the browser can't show itself are handed to other apps, with a prompt unless clearly intended.
struct ExternalURLPolicyTests {
    @Test(arguments: [
        "https://example.com/", "http://example.com/", "file:///tmp/a.html", "about:blank",
        "data:text/html,hi", "blob:https://example.com/1234", "javascript:void(0)", "webkit-extension://abc/popup.html",
        "HTTPS://EXAMPLE.COM/",
    ])
    func webAddressesStayInTheBrowser(address: String) throws {
        let url = try TestSupport.url(address)
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: true) == .loadInBrowser)
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: false) == .loadInBrowser)
    }

    @Test(arguments: ["mailto:someone@example.com", "tel:+15551234567", "facetime:someone@example.com", "MAILTO:a@b.test"])
    func clickedMailAndPhoneLinksOpenDirectly(address: String) throws {
        let url = try TestSupport.url(address)
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: true) == .openExternally(needsConfirmation: false))
        // …but a page redirecting there on its own has to ask.
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: false) == .openExternally(needsConfirmation: true))
    }

    @Test(arguments: ["zoommtg://zoom.us/join?confno=1", "slack://open", "itms-apps://apps.apple.com/app/id1", "x-unknown-app://do/something"])
    func otherAppLinksAlwaysAsk(address: String) throws {
        let url = try TestSupport.url(address)
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: true) == .openExternally(needsConfirmation: true))
        #expect(ExternalURLPolicy.disposition(for: url, isUserClick: false) == .openExternally(needsConfirmation: true))
    }
}

struct PageZoomTests {
    @Test func stepsThroughTheLevels() {
        #expect(PageZoom.step(from: 1, direction: 1) == 1.1)
        #expect(PageZoom.step(from: 1.1, direction: 1) == 1.25)
        #expect(PageZoom.step(from: 1, direction: -1) == 0.9)
        // From a level that isn't on the list (set by an extension, say) snap to the neighbours.
        #expect(PageZoom.step(from: 1.05, direction: 1) == 1.1)
        #expect(PageZoom.step(from: 1.05, direction: -1) == 1)
    }

    @Test func stopsAtTheEnds() {
        #expect(PageZoom.step(from: 3, direction: 1) == 3)
        #expect(PageZoom.step(from: 0.5, direction: -1) == 0.5)
        #expect(PageZoom.step(from: 10, direction: 1) == 3)
        #expect(PageZoom.step(from: 0.1, direction: -1) == 0.5)
    }

    @Test func labelsAsPercent() {
        #expect(PageZoom.label(for: 1) == "100%")
        #expect(PageZoom.label(for: 0.67) == "67%")
        #expect(PageZoom.label(for: 1.25) == "125%")
    }

    @Test func zoomIsRememberedPerSite() throws {
        let defaults = try TestSupport.makeDefaults()
        let store = ZoomStore(defaults: defaults)
        let docs = try TestSupport.url("https://www.docs.test/guide")
        #expect(store.zoom(for: docs) == 1)

        store.setZoom(1.5, for: docs)
        #expect(store.zoom(for: try TestSupport.url("https://docs.test/other/page")) == 1.5)
        #expect(store.zoom(for: try TestSupport.url("https://elsewhere.test/")) == 1)
        // A new store over the same defaults = after a relaunch.
        #expect(ZoomStore(defaults: defaults).zoom(for: docs) == 1.5)

        store.setZoom(1, for: docs)
        #expect(store.zoom(for: docs) == 1)
        #expect(defaults.dictionary(forKey: "zoomByHost")?.isEmpty == true)
    }

    @Test func pagesWithoutAHostAreNotRemembered() throws {
        let store = ZoomStore(defaults: try TestSupport.makeDefaults())
        store.setZoom(2, for: nil)
        store.setZoom(2, for: try TestSupport.url("about:blank"))
        #expect(store.zoom(for: nil) == 1)
        #expect(store.zoom(for: try TestSupport.url("about:blank")) == 1)
    }
}

/// Where downloaded files are written.
struct DownloadDestinationTests {
    private let folder = URL(fileURLWithPath: "/Users/someone/Downloads", isDirectory: true)

    private func name(_ suggested: String, existing: Set<String> = []) -> String {
        DownloadManager.uniqueDestination(for: suggested, in: folder) { existing.contains($0.lastPathComponent) }.lastPathComponent
    }

    @Test func keepsTheSuggestedName() {
        #expect(name("report.pdf") == "report.pdf")
        #expect(name("My Holiday Photos.zip") == "My Holiday Photos.zip")
        #expect(name("archive.tar.gz") == "archive.tar.gz")
    }

    @Test func neverOverwritesAnExistingFile() {
        #expect(name("report.pdf", existing: ["report.pdf"]) == "report 1.pdf")
        #expect(name("report.pdf", existing: ["report.pdf", "report 1.pdf", "report 2.pdf"]) == "report 3.pdf")
        #expect(name("LICENSE", existing: ["LICENSE"]) == "LICENSE 1")
    }

    /// A server chooses the suggested name, so it must not be able to pick where the file lands.
    @Test(arguments: [
        ("../../.zshrc", "zshrc"),
        ("/etc/passwd", "passwd"),
        ("..\\..\\evil.command", "evil.command"),
        ("a/b/c/photo.jpg", "photo.jpg"),
        (".hidden", "hidden"),
        ("", "download"),
        ("..", "download"),
        ("   ", "download"),
    ])
    func hostileNamesStayInsideTheDownloadsFolder(suggested: String, expected: String) {
        let url = DownloadManager.uniqueDestination(for: suggested, in: folder) { _ in false }
        #expect(url.lastPathComponent == expected)
        #expect(url.deletingLastPathComponent().standardizedFileURL.path() == folder.standardizedFileURL.path())
    }
}

/// Links arriving from other apps (Base as default browser) and the find bar's state.
struct ExternalLinksAndFindTests {
    @Test func linksFromOtherAppsOpenInNewSelectedTabs() throws {
        let store = TestSupport.makeStore()
        let tabs = store.open(externalURLs: [try TestSupport.url("https://a.test/"), try TestSupport.url("file:///tmp/page.html")])
        #expect(tabs.count == 2)
        #expect(store.selectedTab?.url?.absoluteString == "file:///tmp/page.html")
    }

    /// Other apps must not be able to make Base run script or app-launching URLs.
    @Test func onlyWebAndFileLinksAreAccepted() throws {
        let store = TestSupport.makeStore()
        let rejected = ["javascript:alert(1)", "data:text/html,<script>1</script>", "mailto:a@b.test", "slack://open"]
        #expect(store.open(externalURLs: try rejected.map(TestSupport.url)).isEmpty)
        #expect(store.activeSpace.allTabs.isEmpty)
    }

    @Test func findBarNeedsAPageAndResetsWhenClosed() throws {
        let store = TestSupport.makeStore()
        store.presentFind()
        #expect(!store.findBar.isPresented) // nothing to search

        try TestSupport.openTabs(["https://a.test/"], in: store)
        store.presentFind()
        #expect(store.findBar.isPresented)
        store.findBar.query = "needle"
        store.findBar.noMatch = true
        store.dismissFind()
        #expect(!store.findBar.isPresented)
        #expect(!store.findBar.noMatch)
        #expect(store.findBar.query == "needle") // kept, so ⌘G can repeat the search
    }

    @Test func linkStatusHidesNoise() {
        #expect(LinkHoverBridge.displayText(for: "https://example.com/page") == "https://example.com/page")
        #expect(LinkHoverBridge.displayText(for: "") == nil)
        #expect(LinkHoverBridge.displayText(for: "javascript:void(0)") == nil)
        let long = "https://example.com/" + String(repeating: "a", count: 500)
        #expect(LinkHoverBridge.displayText(for: long)?.count == 301)
    }
}

/// The private window's store: nothing it does may outlive the window.
struct PrivateBrowsingTests {
    @Test func startsWithItsOwnThrowawayProfile() {
        let store = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        #expect(store.isPrivate)
        #expect(store.spaces.map(\.name) == ["Private"])
        #expect(store.profiles.map(\.name) == ["Private"])
        #expect(store.activeSpace.allTabs.isEmpty)
        #expect(!TestSupport.makeStore().isPrivate)
    }

    @Test func neverWritesTheSessionToDisk() throws {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = BrowserStore(stateURL: stateURL, isPrivate: true)
        try TestSupport.openTabs(["https://secret.test/"], in: store)
        store.saveNow()
        #expect(!FileManager.default.fileExists(atPath: stateURL.path()))

        // And it ignores a session file that is already there.
        let normal = TestSupport.makeStore(stateURL: stateURL)
        try TestSupport.openTabs(["https://everyday.test/"], in: normal)
        normal.saveNow()
        let reopened = BrowserStore(stateURL: stateURL, isPrivate: true)
        #expect(reopened.activeSpace.allTabs.isEmpty)
    }

    @Test func visitsAreNotAddedToHistory() throws {
        let marker = UUID().uuidString.lowercased()
        let privateStore = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        let privateTab = privateStore.openTab(url: try TestSupport.url("https://private-\(marker).test/"))
        privateStore.didFinishNavigation(in: privateTab)

        let normalStore = TestSupport.makeStore()
        let normalTab = normalStore.openTab(url: try TestSupport.url("https://normal-\(marker).test/"))
        normalStore.didFinishNavigation(in: normalTab)

        // Reads run after earlier writes on the history queue, so the normal visit proves the write happened.
        let recorded = HistoryStore.shared.search(marker, limit: 10).map { $0.url.host() ?? "" }
        #expect(recorded == ["normal-\(marker).test"])
    }

    @Test func closingTheWindowForgetsEverything() throws {
        let store = BrowserStore(stateURL: TestSupport.temporaryDirectory().appending(path: "state.json"), isPrivate: true)
        let oldProfile = store.profiles[0].id
        let tabs = try TestSupport.openTabs(["https://a.test/", "https://b.test/"], in: store)
        store.close(tabs[0])
        store.findBar.query = "something I searched for"
        var closed = 0
        store.tabEventObservers.append { if case .closed = $0 { closed += 1 } }

        store.endPrivateSession()
        #expect(store.activeSpace.allTabs.isEmpty)
        #expect(store.recentlyClosed.isEmpty)
        #expect(store.profiles.count == 1)
        #expect(store.profiles[0].id != oldProfile)
        #expect(store.findBar.query.isEmpty)
        #expect(closed == 1)
    }

    @Test func endingASessionDoesNothingToTheNormalWindow() throws {
        let store = TestSupport.makeStore()
        try TestSupport.openTabs(["https://a.test/"], in: store)
        store.endPrivateSession()
        #expect(store.activeSpace.tabs.count == 1)
    }

    @Test func tabsThatOnlyStartedADownloadAreNotKeptForReopening() throws {
        let store = TestSupport.makeStore()
        let tab = store.openTab(url: try TestSupport.url("https://files.test/big.zip"))
        store.close(tab, remember: false)
        #expect(store.recentlyClosed.isEmpty)
        #expect(store.activeSpace.allTabs.isEmpty)
    }
}

/// File names offered by Save Page As….
struct SavePageTests {
    @Test(arguments: [
        ("Example Domain", "Example Domain"),
        ("News: today / tomorrow", "News today tomorrow"),
        ("  spaced\n\tout  ", "spaced out"),
        (".hidden", "hidden"),
        ("", "example.com"),
        ("///", "example.com"),
    ])
    func namesComeFromTheTitleElseTheHost(title: String, expected: String) throws {
        #expect(BrowserStore.suggestedSaveName(title: title, url: try TestSupport.url("https://example.com/a")) == expected)
    }

    @Test func longTitlesAreCutAndMissingAddressesStillGetAName() {
        #expect(BrowserStore.suggestedSaveName(title: String(repeating: "a", count: 500), url: nil).count == 100)
        #expect(BrowserStore.suggestedSaveName(title: "", url: nil) == "Page")
    }
}
