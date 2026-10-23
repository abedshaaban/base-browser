import AppKit
import Observation

enum CommandBarItem: Identifiable {
    case open(URL, text: String)
    case search(SearchEngine, text: String)
    case tab(Tab, spaceName: String)
    case history(HistoryEntry)
    case command(CommandBarAction)

    var id: String {
        switch self {
        case .open: "open"
        case .search: "search"
        case .tab(let tab, _): "tab-\(tab.id)"
        case .history(let entry): "history-\(entry.id)"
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
    @ObservationIgnored private weak var store: BrowserStore?
    @ObservationIgnored private var actions: [CommandBarAction] = []
    @ObservationIgnored private var tabMatches: [CommandBarItem] = []
    @ObservationIgnored private var commandMatches: [CommandBarItem] = []
    @ObservationIgnored private var history: [HistoryEntry] = []
    @ObservationIgnored private var historyTask: Task<Void, Never>?

    private static let maxItems = 8

    init(store: BrowserStore, mode: CommandBarState.Mode) {
        self.store = store
        self.mode = mode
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
    }

    func activateSelection() {
        if items.indices.contains(selection) {
            activate(selection)
        } else if let store, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            store.dismissCommandBar()
            go(query, store: store)
        }
    }

    func activate(_ index: Int) {
        guard let store, items.indices.contains(index) else { return }
        let item = items[index]
        store.dismissCommandBar()
        switch item {
        case .open(_, let text), .search(_, let text): go(text, store: store)
        case .tab(let tab, _): store.select(tab)
        case .history(let entry): go(entry.url.absoluteString, store: store)
        case .command(let action): action.perform()
        }
    }

    func cancel() {
        historyTask?.cancel()
        store?.dismissCommandBar()
    }

    // MARK: Private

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
        let historyRoom = max(0, Self.maxItems - result.count - commands.count)
        result += history
            .filter { $0.url != topURL && !openURLs.contains($0.url) }
            .prefix(historyRoom)
            .map(CommandBarItem.history)
        result += commands
        items = Array(result.prefix(Self.maxItems))
        selection = min(selection, max(items.count - 1, 0))
    }

    private func matchTabs(_ tokens: [String]) -> [CommandBarItem] {
        guard let store, !tokens.isEmpty else { return [] }
        let selectedID = store.selectedTab?.id
        var matches: [(Tab, String)] = []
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
        var actions = [
            CommandBarAction(title: "New Space", icon: "square.stack", shortcut: "⇧⌘N") {
                store.addSpace(name: "Space \(store.spaces.count + 1)")
            },
            CommandBarAction(title: "Toggle Sidebar", icon: "sidebar.left", shortcut: "⌘S") {
                store.isSidebarVisible.toggle()
            },
            store.layoutMode == .sidebar
                ? CommandBarAction(title: "Switch to Top Bar Layout", icon: "rectangle.topthird.inset.filled") { store.layoutMode = .topBar }
                : CommandBarAction(title: "Switch to Sidebar Layout", icon: "sidebar.left") { store.layoutMode = .sidebar },
            CommandBarAction(title: "Reopen Closed Tab", icon: "arrow.uturn.backward", shortcut: "⇧⌘T") {
                store.reopenLastClosedTab()
            },
            CommandBarAction(title: "Show History", icon: "clock", shortcut: "⌘Y") { store.showHistory() },
            CommandBarAction(title: "Clear History", icon: "trash") { store.confirmClearHistory() },
            CommandBarAction(title: "Settings", icon: "gearshape", shortcut: "⌘,", perform: openSettings),
        ]
        if let tab = store.selectedTab {
            let pinned = store.space(containing: tab)?.isPinned(tab) ?? false
            actions += [
                CommandBarAction(title: pinned ? "Unpin Tab" : "Pin Tab", icon: pinned ? "pin.slash" : "pin", shortcut: "⌘D") {
                    store.togglePin(tab)
                },
                CommandBarAction(title: "Copy URL", icon: "link", shortcut: "⇧⌘C") { store.copyCurrentURL() },
                CommandBarAction(title: "Close Tab", icon: "xmark", shortcut: "⌘W") { store.close(tab) },
                CommandBarAction(title: "Reload Page", icon: "arrow.clockwise", shortcut: "⌘R") { tab.reload() },
            ]
        }
        return actions
    }
}
