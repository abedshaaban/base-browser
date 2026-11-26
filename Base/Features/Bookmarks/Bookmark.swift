import Foundation

/// A saved page, or a folder of them. Folders have no address.
nonisolated struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var url: URL?
    var children: [Bookmark] = []

    var isFolder: Bool { url == nil }

    static func page(_ title: String, _ url: URL) -> Bookmark {
        Bookmark(title: title, url: url)
    }

    static func folder(_ title: String, _ children: [Bookmark]) -> Bookmark {
        Bookmark(title: title, url: nil, children: children)
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url.map { $0.host() ?? $0.absoluteString } ?? "Untitled Folder"
    }

    /// Number of pages in this bookmark and everything below it.
    var pageCount: Int {
        isFolder ? children.reduce(0) { $0 + $1.pageCount } : 1
    }

    /// Two addresses that differ only by a trailing slash are the same bookmark.
    static func key(for url: URL) -> String {
        let text = url.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    /// Tidies a tree read from another browser: keeps only pages a tab can show, trims titles,
    /// and drops folders that end up empty.
    static func cleaned(_ bookmarks: [Bookmark]) -> [Bookmark] {
        bookmarks.compactMap { bookmark in
            var bookmark = bookmark
            bookmark.title = bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = bookmark.url {
                guard ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                bookmark.children = []
                return bookmark
            }
            bookmark.children = cleaned(bookmark.children)
            return bookmark.children.isEmpty ? nil : bookmark
        }
    }
}
