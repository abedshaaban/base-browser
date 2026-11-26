import SwiftUI

/// Menu items owned by the command bar feature: Copy URL and History.
struct CommandBarCommands: Commands {
    private let mainStore: BrowserStore
    @FocusedValue(\.browserStore) private var focusedStore
    @AppStorage(DefaultsKey.keyboardShortcuts) private var savedShortcuts = ""

    /// The window in front (normal or private); the main window when none is focused.
    private var currentStore: BrowserStore { focusedStore ?? mainStore }

    init(store: BrowserStore) {
        mainStore = store
    }

    var body: some Commands {
        // Read here, not inside the button actions: focused values are only valid while the menus are built.
        let store = currentStore
        let keys = ShortcutMap(encoded: savedShortcuts)
        CommandGroup(after: .pasteboard) {
            Button("Copy URL") { store.copyCurrentURL() }
                .keyboardShortcut(keys.keyboard(.copyURL))
        }

        CommandMenu("History") {
            Button("Show History") { store.showHistory() }
                .keyboardShortcut(keys.keyboard(.showHistory))
            Divider()
            RecentlyClosedMenu(store: store)
            Button("Clear History…") { store.confirmClearHistory() }
                .keyboardShortcut(keys.keyboard(.clearHistory))
        }
    }
}

/// The tabs closed most recently (by hand or by auto-archive), newest first.
private struct RecentlyClosedMenu: View {
    let store: BrowserStore
    static let limit = 25

    var body: some View {
        Menu("Recently Closed") {
            ForEach(store.recentlyClosed.prefix(Self.limit), id: \.id) { record in
                Button(Self.title(for: record)) { store.reopen(record) }
            }
        }
        .disabled(store.recentlyClosed.isEmpty)
    }

    static func title(for record: TabRecord) -> String {
        let title = record.title.isEmpty ? (record.url?.host() ?? "Untitled") : record.title
        return title.count > 60 ? String(title.prefix(60)) + "…" : title
    }
}
