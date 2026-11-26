import Foundation

/// Persistent, Codable snapshots of the browser state. Runtime objects (`Tab`, `Space`)
/// are built from these on launch and serialized back into them on save.

nonisolated struct Profile: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
}

nonisolated struct TabRecord: Codable, Hashable, Sendable {
    var id: UUID
    var url: URL?
    var title: String
    var lastActiveAt: Date
    /// `WKWebView.interactionState` (back/forward list + scroll), archived as Data.
    var interactionState: Data?
    /// The back/forward list of a Chromium tab. Absent in files saved before Chromium, and for
    /// tabs that have been nowhere but their address.
    var history: TabHistory?
}

/// One step of a tab's back/forward list.
nonisolated struct TabHistoryEntry: Codable, Hashable, Sendable {
    var url: URL
    var title: String

    /// Longer addresses (`data:` pages, mostly) are left out rather than bloating the session file.
    static let maximumAddressLength = 2048

    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    /// Nil for steps that can't be loaded again later: no address yet, a `blob:` that dies with its
    /// page, or one of Chromium's own pages, which Base loads in no tab.
    init?(address: String, title: String) {
        guard !address.isEmpty, address.count <= Self.maximumAddressLength, ChromiumSafety.navigation(to: address) == .load,
              let url = URL(string: address), let scheme = url.scheme?.lowercased(), !["blob", "javascript"].contains(scheme) else { return nil }
        self.init(url: url, title: title)
    }
}

/// A tab's back/forward list as plain addresses and titles. Chromium can't be handed a list to put
/// into a page, so Base keeps it and steps through it itself (see `Tab`'s "Saved history").
nonisolated struct TabHistory: Codable, Hashable, Sendable {
    /// Oldest first.
    var entries: [TabHistoryEntry]
    /// The entry the tab is showing.
    var currentIndex: Int

    /// Steps kept on each side of the one showing.
    static let sideLimit = 50

    /// Nil when there is nowhere to step to; the tab's record has the address already.
    init?(back: [TabHistoryEntry], current: TabHistoryEntry, forward: [TabHistoryEntry]) {
        guard !back.isEmpty || !forward.isEmpty else { return nil }
        let back = back.suffix(Self.sideLimit)
        entries = back + [current] + forward.prefix(Self.sideLimit)
        currentIndex = back.count
    }

    /// The steps before and after the one showing; none for a list that doesn't add up (a damaged file).
    var back: [TabHistoryEntry] { entries.indices.contains(currentIndex) ? Array(entries[..<currentIndex]) : [] }
    var forward: [TabHistoryEntry] { entries.indices.contains(currentIndex) ? Array(entries[(currentIndex + 1)...]) : [] }
}

nonisolated struct SpaceRecord: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var profileID: UUID
    var pinned: [TabRecord]
    var tabs: [TabRecord]
    var selectedTabID: UUID?
}

nonisolated struct AppStateRecord: Codable, Sendable {
    /// The newest format this build understands. A file from a later one is left untouched.
    static let currentVersion = 1

    var version: Int = AppStateRecord.currentVersion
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
        let endpoint = switch self {
        case .google: "https://www.google.com/search"
        case .duckDuckGo: "https://duckduckgo.com/"
        case .kagi: "https://kagi.com/search"
        case .bing: "https://www.bing.com/search"
        case .brave: "https://search.brave.com/search"
        }
        guard var components = URLComponents(string: endpoint) else { return nil }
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
    /// DevTools-style look for the Web Inspector. Defaults to on.
    static let inspectorChromeStyle = "inspectorChromeStyle"
    /// Set once the inspector has been docked to the right for the first time; after that it stays where you put it.
    static let inspectorDidDockRight = "inspectorDidDockRight"
    /// The user's keyboard shortcut changes, as JSON (see `ShortcutMap`). Empty = all defaults.
    static let keyboardShortcuts = "keyboardShortcuts"
    /// The Settings pane that was open last.
    static let settingsTab = "settingsTab"
    /// Set once the setup assistant has been shown, so it only opens by itself on first launch.
    static let setupCompleted = "setupCompleted"
}
