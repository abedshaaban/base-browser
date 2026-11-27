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

        tab.navigationStarted()
        #expect(tab.url?.host() == "evil.test")
        #expect(!tab.showsPendingURL)

        tab.navigationCommitted(to: target)
        #expect(tab.url == target)
        #expect(tab.security == .secure)
    }

    @Test func abandonedPageStartedNavigationLeavesTheAddressAlone() throws {
        let tab = try committedTab("https://evil.test/")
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

        tab.navigationStarted()
        #expect(tab.showsPendingURL)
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

    @Test func insecureContentArrivingLateRemovesTheLock() throws {
        let tab = try committedTab("https://shop.test/")
        #expect(tab.security == .secure)
        tab.securityChanged(hasOnlySecureContent: false)
        #expect(tab.security == .notSecure)
        // The next page starts clean.
        tab.navigationStarted()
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
        // `openChromiumTab` doesn't take the address the opener asked for; it appears once the page commits.
        let tab = Tab(profileID: UUID(), url: nil)
        #expect(tab.url == nil)
        #expect(tab.displayTitle == "New Tab")
        #expect(tab.record.history == nil)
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
}
