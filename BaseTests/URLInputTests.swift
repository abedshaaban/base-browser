import Foundation
import Testing
@testable import Base

/// What the address bar does with typed text: navigate, or search.
struct URLInputTests {
    @Test(arguments: [
        ("https://example.com/a?b=c#d", "https://example.com/a?b=c#d"),
        ("http://example.com", "http://example.com"),
        ("example.com", "https://example.com"),
        ("example.com/path?q=1", "https://example.com/path?q=1"),
        ("sub.example.co.uk", "https://sub.example.co.uk"),
        ("example.com:8080", "https://example.com:8080"),
        ("  example.com\n", "https://example.com"),
        ("localhost", "http://localhost"),
        ("localhost:3000/app", "http://localhost:3000/app"),
        ("192.168.1.1", "https://192.168.1.1"),
        ("192.168.1.1:8080/admin", "https://192.168.1.1:8080/admin"),
        ("about:blank", "about:blank"),
        ("file:///tmp/page.html", "file:///tmp/page.html"),
    ])
    func navigatesToAddresses(input: String, expected: String) {
        #expect(URLInput.url(from: input, engine: .google)?.absoluteString == expected)
    }

    @Test(arguments: ["swift", "what is swift", "foo.bar baz", "hello world.", "a/b", "version 1.2"])
    func searchesForEverythingElse(input: String) throws {
        let url = try #require(URLInput.url(from: input, engine: .duckDuckGo))
        #expect(url.host() == "duckduckgo.com")
        #expect(query(of: url) == input)
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func emptyInputGoesNowhere(input: String) {
        #expect(URLInput.url(from: input, engine: .google) == nil)
    }

    /// Typed script URLs must never be navigated to; they run in the current page's origin.
    @Test(arguments: ["javascript:alert(1)", "JavaScript:alert(document.cookie)", "vbscript:msgbox(1)"])
    func scriptSchemesAreSearchedNotRun(input: String) throws {
        let url = try #require(URLInput.url(from: input, engine: .google))
        #expect(url.scheme == "https")
        #expect(url.host() == "www.google.com")
    }

    /// "mailto:a@b.com" used to be read as the host b.com with a user name and password attached.
    @Test(arguments: ["mailto:someone@example.com", "someone@example.com", "user:secret@example.com"])
    func addressesWithCredentialsOrMailAreNotNavigated(input: String) throws {
        let url = try #require(URLInput.url(from: input, engine: .google))
        #expect(url.host() == "www.google.com")
        #expect(url.user() == nil)
    }

    @Test(arguments: SearchEngine.allCases)
    func everyEngineEncodesTheQuery(engine: SearchEngine) throws {
        let text = "tom & jerry? 100% #1 «ünïcödé»"
        let url = try #require(engine.searchURL(for: text))
        #expect(url.scheme == "https")
        #expect(query(of: url) == text)
    }

    @Test func addressesAreToldApartFromSearches() {
        #expect(URLInput.address(from: " example.com/docs ")?.absoluteString == "https://example.com/docs")
        #expect(URLInput.address(from: "https://example.com")?.absoluteString == "https://example.com")
        #expect(URLInput.address(from: "what is swift") == nil)
        #expect(URLInput.address(from: "javascript:alert(1)") == nil)
        #expect(URLInput.address(from: "") == nil)
    }

    @Test(arguments: [
        ("https://example.com/", "example.com"),
        ("https://example.com/docs?q=1", "example.com/docs?q=1"),
        ("http://localhost:3000/app/", "localhost:3000/app"),
        ("about:blank", "about:blank"),
    ])
    func displayTextDropsTheScheme(address: String, expected: String) throws {
        #expect(URLInput.displayText(for: try #require(URL(string: address))) == expected)
    }

    private func query(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
    }
}
