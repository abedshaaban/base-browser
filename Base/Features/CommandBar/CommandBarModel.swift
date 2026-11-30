import AppKit
import Observation

enum CommandBarItem: Identifiable {
    case open(URL, text: String)
    case search(SearchEngine, text: String)
    case tab(Tab, spaceName: String)
    case history(HistoryEntry)
    case bookmark(Bookmark)
    case command(CommandBarAction)

    var id: String {
        switch self {
        case .open: "open"
        case .search: "search"
        case .tab(let tab, _): "tab-\(tab.id)"
        case .history(let entry): "history-\(entry.id)"
        case .bookmark(let bookmark): "bookmark-\(bookmark.id)"
        case .command(let action): "command-\(action.title)"
        }
    }
}

struct CommandBarAction {
    let title: String
    let icon: String
    var shortcut: String?
    let perform: () -> Void
}

/// Query, results and selection for one presentation of the command bar.
@Observable
final class CommandBarModel {
    let mode: CommandBarState.Mode
    private(set) var query = ""
    /// Full field text when the typed query is inline-completed to a history host.
    private(set) var completion: String?
    private(set) var items: [CommandBarItem] = []
    var selection = 0

    /// Called to show an inline completion: (full text, typed prefix).
    @ObservationIgnored var onCompletion: ((String, String) -> Void)?
    /// Called to put a row's address in the field as ↑/↓ reach it: (text, length of it to leave
    /// unselected). Typing then edits that text.
    @ObservationIgnored var onShowText: ((String, Int) -> Void)?
    @ObservationIgnored private weak var store: BrowserStore?
    @ObservationIgnored private var actions: [CommandBarAction] = []
    @ObservationIgnored private var tabMatches: [CommandBarItem] = []
    @ObservationIgnored private var commandMatches: [CommandBarItem] = []
    @ObservationIgnored private var bookmarkMatches: [Bookmark] = []
    @ObservationIgnored private var history: [HistoryEntry] = []
    @ObservationIgnored private(set) var historyTask: Task<Void, Never>?

    // Looking the site up ahead of Return (see `scheduleLookup`).
    /// Looks a site's name up in a profile. The unit tests, which never start Chromium, put their own here.
    @ObservationIgnored var lookUpHost: (_ host: String, _ profileID: UUID) -> Void
    /// How long the text has to stay as it is before the site it names is looked up.
    @ObservationIgnored var lookupDelay: Duration = .milliseconds(150)
    @ObservationIgnored private(set) var lookupTask: Task<Void, Never>?
    /// The sites looked up while this bar has been showing: each is looked up once.
    @ObservationIgnored private var lookedUpHosts: Set<String> = []

    private static let maxItems = 8

    init(store: BrowserStore, mode: CommandBarState.Mode) {
        self.store = store
        self.mode = mode
        lookUpHost = { [weak store] host, profileID in
            // A private window has no profile folder, and never gets this far either.
            guard let path = store?.chromiumProfilePath(for: profileID) else { return }
            ChromiumRuntime.lookUpHost(host, profilePath: path)
        }
        // The field is made with this text before `start` runs: editing the address starts from it.
        query = initialText
    }

    var initialText: String {
        mode == .editCurrentURL ? store?.selectedTab?.url?.absoluteString ?? "" : ""
    }

    func start(actions: [CommandBarAction]) {
        self.actions = actions
        update(text: initialText, allowCompletion: false)
    }

    func update(text: String, allowCompletion: Bool) {
        let previous = completion
        query = text
        completion = nil
        if allowCompletion, let previous, previous.count > text.count,
           previous.lowercased().hasPrefix(text.lowercased()) {
            setCompletion(text + previous.dropFirst(text.count))
        }

        let tokens = Self.tokens(text)
        history = history.filter { Self.matches(tokens, "\($0.title) \($0.url.absoluteString)") }
        tabMatches = matchTabs(tokens)
        bookmarkMatches = store?.bookmarks.search(tokens, limit: 3) ?? []
        commandMatches = actions
            .filter { action in
                let words = action.title.lowercased().split(separator: " ")
                return !tokens.isEmpty && tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } }
            }
            .map(CommandBarItem.command)
        selection = 0
        rebuild()
        fetchHistory(text, allowCompletion: allowCompletion)
    }

    func moveSelection(_ offset: Int) {
        guard !items.isEmpty else { return }
        selection = (selection + offset + items.count) % items.count
        let (text, unselected) = fieldText(for: items[selection])
        onShowText?(text, unselected)
    }

    /// What the field shows with `item` selected by the keyboard: the address it opens, or, for the
    /// row made from the typed text and for commands, what was typed (with its inline completion).
    func fieldText(for item: CommandBarItem) -> (text: String, unselected: Int) {
        let typed = (query, (query as NSString).length)
        switch item {
        case .open, .search, .command: return completion.map { ($0, typed.1) } ?? typed
        case .tab(let tab, _): return tab.url.map { Self.whole($0.absoluteString) } ?? typed
        case .history(let entry): return Self.whole(entry.url.absoluteString)
        case .bookmark(let bookmark): return bookmark.url.map { Self.whole($0.absoluteString) } ?? typed
        }
    }

    private static func whole(_ text: String) -> (String, Int) { (text, (text as NSString).length) }

    func activateSelection() {
        if items.indices.contains(selection) {
            activate(selection)
        } else if let store, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            stopWaiting()
            store.dismissCommandBar()
            go(query, store: store)
        }
    }

    func activate(_ index: Int) {
        guard let store, items.indices.contains(index) else { return }
        let item = items[index]
        stopWaiting()
        store.dismissCommandBar()
        switch item {
        case .open(_, let text), .search(_, let text): go(text, store: store)
        case .tab(let tab, _): store.select(tab)
        case .history(let entry): go(entry.url.absoluteString, store: store)
        case .bookmark(let bookmark): if let url = bookmark.url { go(url.absoluteString, store: store) }
        case .command(let action): action.perform()
        }
    }

    func cancel() {
        stopWaiting()
        store?.dismissCommandBar()
    }

    // MARK: Private

    /// The bar is going away: history results still on their way are no longer wanted, and neither
    /// is a lookup ahead of a page that is being asked for now, or not at all.
    private func stopWaiting() {
        historyTask?.cancel()
        lookupTask?.cancel()
    }

    private func go(_ input: String, store: BrowserStore) {
        if mode == .newTab { store.open(input: input) } else { store.navigate(input: input) }
    }

    private func setCompletion(_ full: String) {
        completion = full
        onCompletion?(full, query)
    }

    private func fetchHistory(_ text: String, allowCompletion: Bool) {
        historyTask?.cancel()
        guard let profileID = store?.activeSpace.profileID else { return }
        historyTask = Task { [weak self] in
            let entries = await HistoryStore.shared.results(matching: text, profileID: profileID, limit: Self.maxItems)
            guard let self, !Task.isCancelled, text == query else { return }
            history = entries
            if allowCompletion, completion == nil, let full = Self.completion(for: text, in: entries) {
                setCompletion(full)
            }
            rebuild()
        }
    }

    private func rebuild() {
        // What is selected stays selected when results arrive late and land above it.
        let selectedID = items.indices.contains(selection) ? items[selection].id : nil
        var result: [CommandBarItem] = []
        let text = (completion ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        var topURL: URL?
        if !text.isEmpty, let url = URLInput.url(from: text) {
            let engine = SearchEngine.current
            result.append(url == engine.searchURL(for: text) ? .search(engine, text: text) : .open(url, text: text))
            topURL = url
        }
        result += tabMatches.prefix(3)

        let commands = commandMatches.prefix(3)
        let openURLs = Set(tabMatches.compactMap { if case .tab(let tab, _) = $0 { tab.url } else { nil } })
        // Bookmarks are pages the user chose to keep, so they come before pages merely visited.
        let bookmarks = bookmarkMatches.filter { $0.url != topURL && !($0.url.map(openURLs.contains) ?? false) }.prefix(2)
        result += bookmarks.map(CommandBarItem.bookmark)
        let bookmarked = Set(bookmarks.compactMap { $0.url.map(Bookmark.key) })
        let historyRoom = max(0, Self.maxItems - result.count - commands.count)
        result += history
            .filter { $0.url != topURL && !openURLs.contains($0.url) && !bookmarked.contains(Bookmark.key(for: $0.url)) }
            .prefix(historyRoom)
            .map(CommandBarItem.history)
        result += commands
        items = Array(result.prefix(Self.maxItems))
        selection = selectedID.flatMap { id in items.firstIndex { $0.id == id } } ?? min(selection, max(items.count - 1, 0))
        scheduleLookup()
    }

    // MARK: Looking the site up ahead of Return

    /// Chrome's address bar gets in touch with the site it expects to open before Return is pressed.
    /// Base does the part of that which the site can't see: once the text has stayed the same for a
    /// moment, the name of the site the first row would open is looked up, in the profile the page
    /// will load in. Only for a site the user has a bookmark for or has been to in that profile, so
    /// a word that merely reads like an address is never sent to a name server; each site once per
    /// showing of the bar; and never from a private window.
    ///
    /// What it buys, as measured with Chromium 158: the page still does a lookup of its own, which
    /// Chromium doesn't answer from this one. But when nothing has been looked up for half a minute,
    /// the next lookup first waits about 100 ms for the way to the name server to open again, and
    /// this one does that waiting while the user is still typing. Right after another lookup it
    /// gains nothing.
    private func scheduleLookup() {
        lookupTask?.cancel()
        lookupTask = nil
        guard let store, !store.isPrivate, case .open(let url, _)? = items.first,
              let host = Self.hostToLookUp(in: url), !lookedUpHosts.contains(host) else { return }
        // ⌘L starts on the address of the page that is showing, whose site was looked up to show it.
        if mode == .editCurrentURL, store.selectedTab?.url?.host()?.lowercased() == host { return }
        let profileID = targetProfileID(in: store)
        let knownAs = HistoryStore.normalizedHost(of: url)
        let delay = lookupDelay
        lookupTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let bookmarks = self?.store?.bookmarks else { return }
            var isKnown = bookmarks.hasPage(onHost: knownAs)
            if !isKnown { isKnown = await HistoryStore.shared.hasVisited(host: knownAs, profileID: profileID) }
            guard isKnown, !Task.isCancelled, let self, lookedUpHosts.insert(host).inserted else { return }
            lookUpHost(host, profileID)
        }
    }

    /// The profile the page will load in (see `go`): the new tab's, or that of the tab being sent elsewhere.
    private func targetProfileID(in store: BrowserStore) -> UUID {
        mode == .newTab ? store.activeSpace.profileID : store.selectedTab?.profileID ?? store.activeSpace.profileID
    }

    /// The name there is to look up in a web address: none when the host is a number or this Mac itself.
    private static func hostToLookUp(in url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let isNumber = host.contains(":") || host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
        return isNumber || host == "localhost" || host.hasSuffix(".localhost") ? nil : host
    }

    private func matchTabs(_ tokens: [String]) -> [CommandBarItem] {
        guard let store, !tokens.isEmpty else { return [] }
        let selectedID = store.selectedTab?.id
        var matches: [(Tab, String)] = []
        for tab in store.favorites where tab.id != selectedID {
            if Self.matches(tokens, "\(tab.title) \(tab.url?.absoluteString ?? "")") { matches.append((tab, "Favorites")) }
        }
        for space in store.spaces {
            for tab in space.allTabs where tab.id != selectedID {
                if Self.matches(tokens, "\(tab.title) \(tab.url?.absoluteString ?? "")") { matches.append((tab, space.name)) }
            }
        }
        return matches
            .sorted { $0.0.lastActiveAt > $1.0.lastActiveAt }
            .prefix(3)
            .map { CommandBarItem.tab($0.0, spaceName: $0.1) }
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func matches(_ tokens: [String], _ haystack: String) -> Bool {
        let haystack = haystack.lowercased()
        return tokens.allSatisfy(haystack.contains)
    }

    /// Completes a host-like query to the best-ranked history host it prefixes.
    private static func completion(for text: String, in entries: [HistoryEntry]) -> String? {
        let typed = text.lowercased()
        guard !typed.isEmpty, !typed.contains(where: { $0 == " " || $0 == "/" || $0 == ":" }) else { return nil }
        for entry in entries {
            let host = HistoryStore.normalizedHost(of: entry.url)
            if host.count > typed.count, host.hasPrefix(typed) { return text + host.dropFirst(typed.count) }
        }
        return nil
    }
}

extension CommandBarAction {
    static func standard(store: BrowserStore, openSettings: @escaping () -> Void) -> [CommandBarAction] {
        let keys = ShortcutMap.current
        var actions = [
            CommandBarAction(title: "New Space", icon: "square.stack", shortcut: keys[.newSpace]?.display) {
                store.presentSpaceEditor(.create)
            },
            CommandBarAction(title: "Toggle Sidebar", icon: "sidebar.left", shortcut: keys[.toggleSidebar]?.display) {
                store.toggleSidebar()
            },
            store.layoutMode == .sidebar
                ? CommandBarAction(title: "Switch to Top Bar Layout", icon: "rectangle.topthird.inset.filled") { store.layoutMode = .topBar }
                : CommandBarAction(title: "Switch to Sidebar Layout", icon: "sidebar.left") { store.layoutMode = .sidebar },
            CommandBarAction(title: "Reopen Closed Tab", icon: "arrow.uturn.backward", shortcut: keys[.reopenClosedTab]?.display) {
                store.reopenLastClosedTab()
            },
            CommandBarAction(title: "Show History", icon: "clock", shortcut: keys[.showHistory]?.display) { store.showHistory() },
            CommandBarAction(title: "Show Bookmarks", icon: "star", shortcut: keys[.showBookmarks]?.display) { store.showBookmarks() },
            CommandBarAction(title: "Clear History", icon: "trash", shortcut: keys[.clearHistory]?.display) { store.confirmClearHistory() },
            CommandBarAction(title: "Settings", icon: "gearshape", shortcut: "⌘,", perform: openSettings),
            CommandBarAction(title: "Set Up Base", icon: "sparkles") { store.isSetupPresented = true },
            CommandBarAction(title: "Keyboard Shortcuts", icon: "keyboard") {
                SettingsTab.shortcuts.select()
                openSettings()
            },
        ]
        if let tab = store.selectedTab {
            let pinned = store.section(of: tab) != .unpinned
            if !pinned {
                actions.append(CommandBarAction(title: "Pin to Top", icon: "star") { store.pinToTop(tab) })
            }
            actions += [
                CommandBarAction(title: pinned ? "Unpin Tab" : "Pin to Space", icon: pinned ? "pin.slash" : "pin", shortcut: keys[.pinTab]?.display) {
                    store.togglePin(tab)
                },
                CommandBarAction(title: "Copy URL", icon: "link", shortcut: keys[.copyURL]?.display) { store.copyCurrentURL() },
                CommandBarAction(
                    title: tab.url.map(store.bookmarks.contains) == true ? "Remove Bookmark" : "Bookmark This Page",
                    icon: "star", shortcut: keys[.bookmarkPage]?.display
                ) { store.toggleBookmarkForCurrentPage() },
                CommandBarAction(title: "Close Tab", icon: "xmark", shortcut: keys[.closeTab]?.display) { store.dismiss(tab) },
                CommandBarAction(title: "Reload Page", icon: "arrow.clockwise", shortcut: keys[.reload]?.display) { tab.reload() },
            ]
        }
        return actions
    }
}
