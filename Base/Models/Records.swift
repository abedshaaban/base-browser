import Foundation

/// Persistent, Codable snapshots of the browser state. Runtime objects (`Tab`, `Space`)
/// are built from these on launch and serialized back into them on save.

struct Profile: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
}

struct TabRecord: Codable, Hashable {
    var id: UUID
    var url: URL?
    var title: String
    var lastActiveAt: Date
    /// `WKWebView.interactionState` (back/forward list + scroll), archived as Data.
    var interactionState: Data?
}

struct SpaceRecord: Codable, Hashable {
    var id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var profileID: UUID
    var pinned: [TabRecord]
    var tabs: [TabRecord]
    var selectedTabID: UUID?
}

struct AppStateRecord: Codable {
    var version: Int = 1
    var profiles: [Profile]
    var spaces: [SpaceRecord]
    var activeSpaceID: UUID?
    var recentlyClosed: [TabRecord] = []
}

enum LayoutMode: String, Codable, CaseIterable, Identifiable {
    case sidebar
    case topBar

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .topBar: "Top Bar"
        }
    }
}

enum SearchEngine: String, CaseIterable, Identifiable {
    case google, duckDuckGo, kagi, bing, brave

    var id: String { rawValue }
    var title: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .kagi: "Kagi"
        case .bing: "Bing"
        case .brave: "Brave Search"
        }
    }

    func searchURL(for query: String) -> URL? {
        var components: URLComponents
        switch self {
        case .google: components = URLComponents(string: "https://www.google.com/search")!
        case .duckDuckGo: components = URLComponents(string: "https://duckduckgo.com/")!
        case .kagi: components = URLComponents(string: "https://kagi.com/search")!
        case .bing: components = URLComponents(string: "https://www.bing.com/search")!
        case .brave: components = URLComponents(string: "https://search.brave.com/search")!
        }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.url
    }
}

/// UserDefaults keys shared across features. Use with `@AppStorage(DefaultsKey.x)`.
enum DefaultsKey {
    static let layoutMode = "layoutMode"
    static let searchEngine = "searchEngine"
    /// Minutes of inactivity before a background tab's web view is discarded. 0 = never.
    static let suspendAfterMinutes = "suspendAfterMinutes"
    /// Hours before unpinned tabs are auto-archived (closed). 0 = never.
    static let archiveAfterHours = "archiveAfterHours"
    static let sidebarWidth = "sidebarWidth"
}
