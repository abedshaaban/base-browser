import AppKit
import Foundation
import Testing
@testable import Base

/// What the address field is allowed to show. A page can start a navigation that never arrives and
/// keep its own content on screen; showing the new address meanwhile would let it pose as that site.
struct AddressFieldTests {
    private func committedTab(_ address: String) throws -> Tab {
        let tab = Tab(profileID: UUID(), url: nil)
        tab.navigationCommitted(to: try TestSupport.url(address))
        return tab
    }

    @Test func pageStartedNavigationKeepsTheOldAddressUntilItArrives() throws {
        let tab = try committedTab("https://evil.test/")
        let target = try TestSupport.url("https://bank.test:8443/login")

        tab.navigationRequested()
        tab.webViewURLChanged(to: target)
        tab.navigationStarted()
        #expect(tab.url?.host() == "evil.test")
        #expect(!tab.showsPendingURL)

        tab.navigationCommitted(to: target)
        #expect(tab.url == target)
        #expect(tab.security == .secure)
    }

    @Test func abandonedPageStartedNavigationLeavesTheAddressAlone() throws {
        let tab = try committedTab("https://evil.test/")
        tab.navigationRequested()
        tab.webViewURLChanged(to: try TestSupport.url("https://bank.test/"))
        tab.navigationStarted()
        // Cancelled by the page (or turned into a download): no error page, same address.
        tab.navigationFailed(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), currentURL: try TestSupport.url("https://evil.test/"))
        #expect(tab.url?.host() == "evil.test")
        #expect(tab.loadError == nil)
    }

    @Test func typedAddressShowsRightAwayButWithoutALock() throws {
        let tab = try committedTab("https://old.test/")
        tab.load(try TestSupport.url("https://new.test/"))
        #expect(tab.url?.host() == "new.test")
        #expect(tab.showsPendingURL)
        #expect(tab.security == .unknown)

        // A redirect on the way is followed.
        tab.navigationRequested()
        tab.webViewURLChanged(to: try TestSupport.url("https://www.new.test/home"))
        tab.navigationStarted()
        #expect(tab.url?.absoluteString == "https://www.new.test/home")
        #expect(tab.security == .unknown)

        tab.navigationCommitted(to: try TestSupport.url("https://www.new.test/home"))
        #expect(!tab.showsPendingURL)
        #expect(tab.security == .secure)
    }

    @Test func failedTypedAddressShowsTheErrorForThatAddress() throws {
        let tab = try committedTab("https://old.test/")
        let target = try TestSupport.url("https://down.test/")
        tab.load(target)
        tab.navigationStarted()
        tab.navigationFailed(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost), currentURL: try TestSupport.url("https://old.test/"))
        #expect(tab.loadError?.kind == .hostNotFound)
        #expect(tab.url == target)
        #expect(!tab.showsPendingURL)
    }

    @Test func movesWithinThePageShowImmediately() throws {
        let tab = try committedTab("https://app.test/inbox")
        // history.pushState: the address changes with no navigation at all.
        tab.webViewURLChanged(to: try TestSupport.url("https://app.test/inbox/42"))
        #expect(tab.url?.path() == "/inbox/42")

        // A link to an anchor asks for permission but never commits.
        tab.navigationRequested()
        tab.webViewURLChanged(to: try TestSupport.url("https://app.test/inbox/42#reply"))
        #expect(tab.url?.fragment() == "reply")
        // …and must not leave the tab waiting, ignoring later changes.
        tab.webViewURLChanged(to: try TestSupport.url("https://app.test/sent"))
        #expect(tab.url?.path() == "/sent")
    }

    @Test func insecureContentArrivingLateRemovesTheLock() throws {
        let tab = try committedTab("https://shop.test/")
        #expect(tab.security == .secure)
        tab.securityChanged(hasOnlySecureContent: false)
        #expect(tab.security == .notSecure)
        // The next page starts clean.
        tab.navigationRequested()
        tab.navigationCommitted(to: try TestSupport.url("https://shop.test/cart"), hasOnlySecureContent: true)
        #expect(tab.security == .secure)
    }

    @Test func aNewSiteDoesNotKeepThePreviousSitesIcon() throws {
        let tab = try committedTab("https://one.test/")
        tab.favicon = NSImage(size: NSSize(width: 16, height: 16))
        tab.navigationCommitted(to: try TestSupport.url("https://one.test/other"))
        #expect(tab.favicon != nil)
        tab.navigationCommitted(to: try TestSupport.url("https://two.test/"))
        #expect(tab.favicon == nil)
    }

    @Test func popUpsStartWithoutAnAddress() {
        // `adoptTab` no longer takes the address the opener asked for; it appears once the page commits.
        let tab = Tab(profileID: UUID(), url: nil)
        #expect(tab.url == nil)
        #expect(tab.displayTitle == "New Tab")
        #expect(tab.record.interactionState == nil)
    }
}

/// Limits on what a page can throw at the user.
struct PagePromptTests {
    @Test func secondDialogOffersToStopThem() {
        var gate = PagePromptGate()
        let offers = [gate.registerDialog(), gate.registerDialog(), gate.registerDialog()]
        #expect(offers == [false, true, true])
        gate.isSuppressed = true
        gate.reset()
        #expect(!gate.isSuppressed)
        let afterReset = gate.registerDialog()
        #expect(!afterReset)
    }

    @Test func aPageCanLaunchAnotherAppOnceWithoutAClick() {
        var gate = PagePromptGate()
        let start = Date.now
        func allowed(click: Bool, after seconds: TimeInterval) -> Bool {
            gate.allowsExternalOpen(isUserClick: click, now: start.addingTimeInterval(seconds))
        }
        let unprompted = [allowed(click: false, after: 0), allowed(click: false, after: 60)]
        #expect(unprompted == [true, false])
        // Clicks still work, but not in a burst (a script can fake a click).
        let clicks = [allowed(click: true, after: 61), allowed(click: true, after: 61.2), allowed(click: true, after: 63)]
        #expect(clicks == [true, false, true])
        gate.reset()
        let afterReset = allowed(click: false, after: 64)
        #expect(afterReset)
    }

    @Test func committingAPageResetsItsLimits() throws {
        let tab = Tab(profileID: UUID(), url: nil)
        _ = tab.prompts.registerDialog()
        tab.prompts.isSuppressed = true
        tab.navigationCommitted(to: try TestSupport.url("https://next.test/"))
        #expect(!tab.prompts.isSuppressed)
        #expect(tab.prompts.dialogCount == 0)
    }

    @Test func dialogsNameTheSiteAndClipLongText() {
        #expect(WebDialogs.title(forOrigin: "example.com") == "example.com says")
        #expect(WebDialogs.title(forOrigin: "") == "This page says")
        #expect(WebDialogs.title(forOrigin: nil) == "This page says")
        #expect(WebDialogs.clipped("short") == "short")
        let long = String(repeating: "x", count: WebDialogs.maxMessageLength + 500)
        #expect(WebDialogs.clipped(long).count == WebDialogs.maxMessageLength + 1)
    }
}

/// Rules behind the page context menu that keep a web page from steering it.
struct ContextMenuRuleTests {
    @Test func webPagesCannotSendTheMenuToLocalFilesOrDataPages() throws {
        let web = try TestSupport.url("https://site.test/")
        let local = try TestSupport.url("file:///Users/me/notes/index.html")
        #expect(PageContextMenu.opensInTab(try TestSupport.url("https://other.test/a"), from: web))
        #expect(!PageContextMenu.opensInTab(try TestSupport.url("file:///Users/me/Downloads/x.html"), from: web))
        #expect(!PageContextMenu.opensInTab(try TestSupport.url("data:text/html,<h1>hi</h1>"), from: web))
        #expect(!PageContextMenu.opensInTab(try TestSupport.url("blob:https://site.test/1234"), from: web))
        #expect(!PageContextMenu.opensInTab(try TestSupport.url("javascript:alert(1)"), from: web))
        // A page on this Mac may link to its neighbours.
        #expect(PageContextMenu.opensInTab(try TestSupport.url("file:///Users/me/notes/other.html"), from: local))
        #expect(!PageContextMenu.opensInTab(try TestSupport.url("file:///etc/hosts"), from: nil))
    }

    @Test(arguments: [
        ("https://site.test/a/b?token=1#frag", "https://site.test/file.zip", "https://site.test/a/b?token=1"),
        ("https://site.test/a/b?token=1", "https://cdn.other.test/file.zip", "https://site.test/"),
        ("https://user:pw@site.test/a", "https://site.test/file.zip", "https://site.test/a"),
        ("https://site.test:8443/a", "https://site.test/file.zip", "https://site.test:8443/"),
    ])
    func downloadsSendNoMoreReferrerThanABrowserWould(page: String, target: String, expected: String) throws {
        #expect(PageContextMenu.referrer(for: try TestSupport.url(target), from: try TestSupport.url(page)) == expected)
    }

    @Test func noReferrerWhenLeavingHTTPSOrFromLocalPages() throws {
        let insecure = try TestSupport.url("http://plain.test/file.zip")
        #expect(PageContextMenu.referrer(for: insecure, from: try TestSupport.url("https://site.test/secret")) == nil)
        #expect(PageContextMenu.referrer(for: insecure, from: try TestSupport.url("file:///Users/me/page.html")) == nil)
        #expect(PageContextMenu.referrer(for: insecure, from: try TestSupport.url("http://plain.test/page")) == "http://plain.test/page")
    }

    @Test func clickDetailsGoStale() {
        let now = Date.now
        #expect(PageContextInfo().isCurrent(at: now))
        let fresh = PageContextInfo(linkURL: URL(string: "https://a.test/"), reportedAt: now.addingTimeInterval(-0.2))
        #expect(fresh.isCurrent(at: now))
        // Left over from an earlier click (the page swallowed the real one): not trusted for this menu.
        let stale = PageContextInfo(linkURL: URL(string: "https://evil.test/"), reportedAt: now.addingTimeInterval(-30))
        #expect(!stale.isCurrent(at: now))
    }

    @Test func extensionsCanOnlySendTabsToTheWeb() throws {
        #expect(ExtensionHost.mayOpen(try TestSupport.url("https://example.com/")))
        #expect(ExtensionHost.mayOpen(try TestSupport.url("about:blank")))
        #expect(!ExtensionHost.mayOpen(try TestSupport.url("file:///Users/me/.ssh/id_rsa")))
        #expect(!ExtensionHost.mayOpen(try TestSupport.url("javascript:alert(1)")))
        #expect(!ExtensionHost.mayOpen(try TestSupport.url("facetime:123")))
    }
}
