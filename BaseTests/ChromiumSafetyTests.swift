import Foundation
import Testing
@testable import Base

/// The rules Base adds to Chromium's: where a tab may go, who a permission question names, what a
/// sign-in prompt may claim.
struct ChromiumSafetyTests {
    @Test(arguments: [
        "chrome://settings", "CHROME://gpu", "chrome-untrusted://x", "devtools://devtools/bundled/inspector.html",
        "chrome-devtools://x", "view-source:https://example.com", " view-source:https://example.com",
        "about:gpu", "about:settings", "About:Version",
    ])
    func internalPagesAreNeverLoaded(address: String) {
        #expect(ChromiumSafety.navigation(to: address) == .refuse)
    }

    @Test(arguments: ["https://example.com", "http://127.0.0.1:8080/x", "about:blank", "about:blank#top", "about:srcdoc", "data:text/html,hi", "blob:https://a.test/1"])
    func pagesLoad(address: String) {
        #expect(ChromiumSafety.navigation(to: address) == .load)
    }

    @Test(arguments: ["mailto:a@b.test", "tel:123", "zoommtg://join", "base-sec-test:x"])
    func otherAppsLinksAreExternal(address: String) {
        #expect(ChromiumSafety.navigation(to: address) == .external)
    }

    @Test func schemeIsReadFromTheTextItself() {
        #expect(ChromiumSafety.scheme(of: "  VIEW-SOURCE:x") == "view-source")
        #expect(ChromiumSafety.scheme(of: "example.com/a:b") == nil)
        #expect(ChromiumSafety.scheme(of: "1abc:x") == nil)
    }

    @Test func aFrameFromAnotherSiteIsNamedAsItself() {
        let inFrame = ChromiumSafety.requester(origin: "https://ads.test", pageAddress: "https://news.test/story")
        #expect(inFrame.host == "ads.test")
        #expect(inFrame.embeddedIn == "news.test")

        let samePage = ChromiumSafety.requester(origin: "https://news.test", pageAddress: "https://news.test/story")
        #expect(samePage.host == "news.test")
        #expect(samePage.embeddedIn == nil)

        let question = SitePermission.question(host: inFrame.host, embeddedIn: inFrame.embeddedIn, permissions: ["camera", "microphone"])
        #expect(question == "ads.test (shown inside news.test) wants to use your camera and your microphone")
    }

    @Test func grantsBelongToTheSiteThatAsked() {
        var grants = ChromiumSafety.Grants()
        grants.allow(["camera"], origin: "https://meet.test", pageAddress: "https://meet.test/room")
        #expect(grants.covers(["camera"], origin: "https://meet.test", pageAddress: "https://meet.test/other"))
        // Not what it wasn't given, not another site, not the same site inside another page.
        #expect(!grants.covers(["camera", "microphone"], origin: "https://meet.test", pageAddress: "https://meet.test/room"))
        #expect(!grants.covers(["camera"], origin: "https://evil.test", pageAddress: "https://meet.test/room"))
        #expect(!grants.covers(["camera"], origin: "https://meet.test", pageAddress: "https://evil.test/"))
        #expect(!grants.covers([], origin: "https://meet.test", pageAddress: "https://meet.test/room"))
        grants.reset()
        #expect(!grants.covers(["camera"], origin: "https://meet.test", pageAddress: "https://meet.test/room"))
    }

    @Test func requestersWithoutASiteAreNeverRemembered() {
        var grants = ChromiumSafety.Grants()
        grants.allow(["location"], origin: "null", pageAddress: "https://a.test/")
        #expect(!grants.covers(["location"], origin: "null", pageAddress: "https://a.test/"))
    }

    @Test func signInPromptsNameTheServerAndItsPort() {
        #expect(ChromiumSafety.serverName(host: "a.test", port: 443, address: "https://a.test/x") == "a.test")
        #expect(ChromiumSafety.serverName(host: "a.test", port: 8443, address: "https://a.test:8443/x") == "a.test:8443")
        #expect(ChromiumSafety.serverName(host: "a.test", port: 443, address: "http://a.test:443/x") == "a.test:443")
        #expect(ChromiumSafety.isEncrypted("https://a.test/"))
        #expect(!ChromiumSafety.isEncrypted("http://a.test/"))
    }

    @Test func onlyThePagesOwnSiteMayAskForAPassword() {
        let pages: [String?] = ["https://a.test/page", nil]
        #expect(ChromiumSafety.signInBelongsToPage(address: "https://a.test/api", pageAddresses: pages))
        #expect(!ChromiumSafety.signInBelongsToPage(address: "https://b.test/pixel", pageAddresses: pages))
        #expect(!ChromiumSafety.signInBelongsToPage(address: "http://a.test/api", pageAddresses: pages))
    }
}
