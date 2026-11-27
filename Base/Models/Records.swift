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
    /// The tab's back/forward list. Absent in files saved before Chromium, and for tabs that have
    /// been nowhere but their address. (Files from the WebKit days also hold an `interactionState`,
    /// which nothing reads any more: decoding skips it, so those tabs still come back.)
    var history: TabHistory?
    /// Where a tab pinned to its space goes back to (see `PinnedPage`). Absent for every other tab,
    /// and in files saved before tabs could be pinned to a space.
    var pinnedPage: PinnedPage?
    /// The profile the tab's page loads in, saved only where it isn't the space's: always for a
    /// favorite, which belongs to no space, and for a tab opened from one. Absent everywhere else.
    var profileID: UUID?
}

/// The page a tab was pinned to its space on. The tab can go elsewhere, and is brought back here when
/// its page is put away (the × on its row) or by "Go Back to Pinned Page".
nonisolated struct PinnedPage: Codable, Hashable, Sendable {
    var url: URL
    var title: String

    /// Whether `url` is still this page. A page Chromium has committed often differs from the typed
    /// address only by a trailing slash or a fragment, and that shouldn't count as having left it.
    func matches(_ url: URL?) -> Bool {
        guard let url else { return false }
        return Self.key(url) == Self.key(self.url)
    }

    private static func key(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        components.host = components.host?.lowercased()
        components.scheme = components.scheme?.lowercased()
        return components.string ?? url.absoluteString
    }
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
    /// The space's own favorites, from before favorites were shared by every space. Moved into
    /// `AppStateRecord.favorites` on load and saved empty since, so files from then still decode.
    var pinned: [TabRecord] = []
    var tabs: [TabRecord]
    /// May be a favorite: those show in whichever space they are selected in.
    var selectedTabID: UUID?
    /// The tabs and folders pinned to the space, under its name. Absent in files saved before tabs
    /// could be pinned to a space; read as none.
    var pinnedItems: [PinnedItemRecord]?
    /// Whether the pinned list is folded away under the space's name. Absent in files saved before it
    /// could be; read as open.
    var isPinnedListCollapsed: Bool?
    /// How strongly the space's color tints the window (`SpaceTint`). Absent when it is the usual
    /// strength, and in files saved before it could be changed.
    var tintIntensity: Double?
    /// "light" or "dark" (`SpaceAppearance`); absent for Auto, and in older files. Kept as text so a
    /// value this version doesn't know is read as Auto instead of failing the whole file.
    var appearance: String?
    /// The sidebar's film grain, 0…1; absent when there is none.
    var grain: Double?
}

/// One entry of a space's pinned list: a tab, or a folder of more entries.
/// Saved as `{"tab": {…}}` or `{"folder": {…}}`.
nonisolated enum PinnedItemRecord: Codable, Hashable, Sendable {
    case tab(TabRecord)
    case folder(PinnedFolderRecord)

    private enum CodingKeys: String, CodingKey { case tab, folder }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let tab = try container.decodeIfPresent(TabRecord.self, forKey: .tab) {
            self = .tab(tab)
        } else {
            self = .folder(try container.decode(PinnedFolderRecord.self, forKey: .folder))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .tab(let tab): try container.encode(tab, forKey: .tab)
        case .folder(let folder): try container.encode(folder, forKey: .folder)
        }
    }
}

nonisolated struct PinnedFolderRecord: Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var isCollapsed: Bool
    var children: [PinnedItemRecord]
}

nonisolated struct AppStateRecord: Codable, Sendable {
    /// The newest format this build understands. A file from a later one is left untouched.
    static let currentVersion = 1

    var version: Int = AppStateRecord.currentVersion
    var profiles: [Profile]
    var spaces: [SpaceRecord]
    var activeSpaceID: UUID?
    var recentlyClosed: [TabRecord] = []
    /// The favorites grid every space shows at its top. Nil in files saved while each space had a
    /// grid of its own (`SpaceRecord.pinned`); those are gathered into one on load.
    var favorites: [TabRecord]?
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
    /// Minutes of inactivity before a background tab's page is discarded. 0 = never; not set = the
    /// default (see `TabSleep`).
    static let suspendAfterMinutes = "suspendAfterMinutes"
    /// Whether idle tabs are suspended sooner on battery and in Low Power Mode. Not set = yes.
    static let suspendSoonerOnBattery = "suspendSoonerOnBattery"
    /// Hours before unpinned tabs are auto-archived (closed). 0 = never.
    static let archiveAfterHours = "archiveAfterHours"
    static let sidebarWidth = "sidebarWidth"
    /// The user's keyboard shortcut changes, as JSON (see `ShortcutMap`). Empty = all defaults.
    static let keyboardShortcuts = "keyboardShortcuts"
    /// The Settings pane that was open last.
    static let settingsTab = "settingsTab"
    /// Set once the setup assistant has been shown, so it only opens by itself on first launch.
    static let setupCompleted = "setupCompleted"
}
