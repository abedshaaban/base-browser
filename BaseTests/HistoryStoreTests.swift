import Foundation
import Testing
@testable import Base

/// Browsing history: recording, per-profile isolation, search and ranking.
/// Writes are queued and reads run on the same serial queue, so reads always see earlier writes.
struct HistoryStoreTests {
    private let history = HistoryStore(databaseURL: TestSupport.temporaryDirectory().appending(path: "history.sqlite"))
    private let profile = UUID()

    private func visit(_ string: String, title: String = "", times: Int = 1, profile: UUID? = nil) throws {
        let url = try TestSupport.url(string)
        for _ in 0..<times { history.record(url: url, title: title, profileID: profile ?? self.profile) }
    }

    private func urls(_ query: String, profileID: UUID? = nil, limit: Int = 8) -> [String] {
        history.search(query, profileID: profileID, limit: limit).map(\.url.absoluteString)
    }

    @Test func recordsVisitsAndCountsRepeats() throws {
        try visit("https://example.com/", title: "Example")
        try visit("https://example.com/", title: "")
        try visit("https://example.com/", title: "Example Domain")

        let entries = history.search("", profileID: profile)
        #expect(entries.count == 1)
        #expect(entries.first?.visitCount == 3)
        // An empty title (page still loading) must not erase a known one.
        #expect(entries.first?.title == "Example Domain")
    }

    @Test func ignoresPagesThatAreNotWebOrFiles() throws {
        try visit("about:blank")
        try visit("data:text/html,hi")
        try visit("file:///tmp/page.html")
        #expect(urls("") == ["file:///tmp/page.html"])
    }

    @Test func emptyQueryReturnsMostRecentFirst() throws {
        try visit("https://first.test/")
        try visit("https://second.test/")
        try visit("https://third.test/")
        #expect(urls("", profileID: profile, limit: 2) == ["https://third.test/", "https://second.test/"])
    }

    @Test func profilesDoNotSeeEachOthersHistory() throws {
        let other = UUID()
        try visit("https://mine.test/")
        try visit("https://theirs.test/", profile: other)
        try visit("https://shared.test/")
        try visit("https://shared.test/", profile: other)

        #expect(Set(urls("test", profileID: profile)) == ["https://mine.test/", "https://shared.test/"])
        #expect(Set(urls("test", profileID: other)) == ["https://theirs.test/", "https://shared.test/"])
        // Across profiles a page is listed once.
        #expect(urls("shared").count == 1)
    }

    @Test func everyWordMustMatchUrlOrTitle() throws {
        try visit("https://swift.org/documentation/", title: "Swift Documentation")
        try visit("https://swift.org/blog/", title: "Swift Blog")
        #expect(urls("swift") .count == 2)
        #expect(urls("SWIFT blog") == ["https://swift.org/blog/"])
        #expect(urls("swift rust").isEmpty)
    }

    @Test func siteYouTypeBeatsPagesThatMerelyMentionIt() throws {
        try visit("https://example.com/github-tips", title: "GitHub tips", times: 3)
        try visit("https://www.github.com/")
        #expect(urls("git").first == "https://www.github.com/")
    }

    @Test func moreVisitedPagesRankHigher() throws {
        try visit("https://docs.test/rare")
        try visit("https://docs.test/common", times: 5)
        #expect(urls("docs") == ["https://docs.test/common", "https://docs.test/rare"])
    }

    @Test func wildcardCharactersAreMatchedLiterally() throws {
        try visit("https://shop.test/plain")
        try visit("https://shop.test/50%25-off")
        try visit("https://shop.test/snake_case")
        #expect(urls("%") == ["https://shop.test/50%25-off"])
        #expect(urls("_") == ["https://shop.test/snake_case"])
    }

    @Test func entriesCanBeDeletedAndCleared() throws {
        let other = UUID()
        try visit("https://a.test/")
        try visit("https://b.test/")
        try visit("https://c.test/", profile: other)

        history.delete(url: try TestSupport.url("https://a.test/"), profileID: profile)
        #expect(urls("", profileID: profile) == ["https://b.test/"])

        history.clear(profileID: profile)
        #expect(urls("", profileID: profile).isEmpty)
        #expect(urls("", profileID: other) == ["https://c.test/"])

        history.clearAll()
        #expect(urls("").isEmpty)
    }

    @Test func resultsRespectTheLimit() throws {
        for index in 0..<20 { try visit("https://many.test/page\(index)") }
        #expect(urls("many", limit: 5).count == 5)
        #expect(urls("", profileID: profile, limit: 3).count == 3)
    }

    @Test func asyncSearchMatchesSyncSearch() async throws {
        try visit("https://async.test/")
        let entries = await history.results(matching: "async", profileID: profile)
        #expect(entries.map(\.url.absoluteString) == ["https://async.test/"])
    }

    @Test func hostNormalization() throws {
        #expect(HistoryStore.normalizedHost(of: try TestSupport.url("https://WWW.Example.com/x")) == "example.com")
        #expect(HistoryStore.normalizedHost(of: try TestSupport.url("https://news.example.com/")) == "news.example.com")
        #expect(HistoryStore.stripScheme("https://www.example.com") == "example.com")
        #expect(HistoryStore.stripScheme("HTTP://example.com") == "example.com")
        #expect(HistoryStore.stripScheme("example.com") == "example.com")
    }
}
