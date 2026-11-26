import Foundation
import Testing
@testable import Base

/// Shared fixtures. Every store built here lives in its own temporary directory,
/// and no helper creates a web view, so the suite never touches the network.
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

    /// A private defaults domain so tests don't depend on (or change) the user's settings.
    static func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "BaseTests-\(UUID().uuidString)"))
    }
}

extension Space {
    var tabURLs: [String] { tabs.map { $0.url?.absoluteString ?? "" } }
    var pinnedURLs: [String] { pinnedTabs.map { $0.url?.absoluteString ?? "" } }
}
