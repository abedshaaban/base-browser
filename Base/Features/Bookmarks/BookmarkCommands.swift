import SwiftUI

/// The Bookmarks menu: bookmark the current page, open the list, and the bookmarks themselves.
struct BookmarkCommands: Commands {
    private let mainStore: BrowserStore
    @FocusedValue(\.browserStore) private var focusedStore
    @AppStorage(DefaultsKey.keyboardShortcuts) private var savedShortcuts = ""

    init(store: BrowserStore) {
        mainStore = store
    }

    var body: some Commands {
        // Read here, not inside the button actions: focused values are only valid while the menus are built.
        let store = focusedStore ?? mainStore
        let keys = ShortcutMap(encoded: savedShortcuts)
        CommandMenu("Bookmarks") {
            BookmarkToggleButton(store: store)
                .keyboardShortcut(keys.keyboard(.bookmarkPage))
            Button("Show Bookmarks") { store.showBookmarks() }
                .keyboardShortcut(keys.keyboard(.showBookmarks))
            Divider()
            BookmarkMenuItems(bookmarks: store.bookmarks.roots, store: store)
        }
    }
}

/// "Bookmark This Page" or "Remove Bookmark", depending on the page in front.
private struct BookmarkToggleButton: View {
    let store: BrowserStore

    var body: some View {
        let url = store.selectedTab?.url
        let isBookmarked = url.map(store.bookmarks.contains) ?? false
        Button(isBookmarked ? "Remove Bookmark" : "Bookmark This Page") { store.toggleBookmarkForCurrentPage() }
            .disabled(url == nil)
    }
}

/// One level of the bookmark tree as menu items; folders become submenus.
private struct BookmarkMenuItems: View {
    let bookmarks: [Bookmark]
    let store: BrowserStore

    /// A menu with thousands of items is slow to build and no use to read; the list has the rest.
    static let limit = 40

    var body: some View {
        ForEach(bookmarks.prefix(Self.limit)) { bookmark in
            if bookmark.isFolder {
                Menu(bookmark.displayTitle) {
                    BookmarkMenuItems(bookmarks: bookmark.children, store: store)
                }
            } else if let url = bookmark.url {
                Button(bookmark.displayTitle) { store.openTab(url: url) }
            }
        }
        if bookmarks.count > Self.limit {
            Divider()
            Button("\(bookmarks.count - Self.limit) More…") { store.showBookmarks() }
        }
    }
}

extension BrowserStore {
    func showBookmarks() {
        dismissCommandBar()
        commandBar.isBookmarksPresented = true
    }

    func toggleBookmarkForCurrentPage() {
        guard let tab = selectedTab, let url = tab.url else { return }
        let added = bookmarks.toggle(url: url, title: tab.title)
        showToast(added ? "Bookmarked" : "Bookmark Removed", symbol: added ? "star.fill" : "star.slash")
    }
}
