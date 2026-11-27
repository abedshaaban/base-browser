import Foundation
import Observation

/// The user's bookmarks: a small tree kept in `bookmarks.json` and saved on every change.
@Observable
final class BookmarkStore {
    static let shared = BookmarkStore(fileURL: AppPaths.supportDirectory.appending(path: "bookmarks.json"))

    private(set) var roots: [Bookmark]
    @ObservationIgnored private let fileURL: URL
    /// The tree flattened for lookups; rebuilt after a change, not on every keystroke.
    @ObservationIgnored private var index: Index?

    init(fileURL: URL) {
        self.fileURL = fileURL
        roots = DataFile.load([Bookmark].self, from: fileURL) ?? []
    }

    // MARK: Looking things up

    /// A page with the names of the folders it sits in ("Imported from Arc › Work").
    struct Entry: Identifiable, Hashable {
        let bookmark: Bookmark
        let folderPath: String
        var id: UUID { bookmark.id }
    }

    /// Every page, in tree order.
    var pages: [Entry] { currentIndex.pages }

    var isEmpty: Bool { roots.isEmpty }

    func contains(_ url: URL) -> Bool {
        currentIndex.keys.contains(Bookmark.key(for: url))
    }

    /// Whether any bookmark is a page on `host`, compared as history compares hosts (no "www.").
    func hasPage(onHost host: String) -> Bool {
        currentIndex.hosts.contains(host)
    }

    /// Pages whose title or address contains every word, one per address.
    func search(_ tokens: [String], limit: Int) -> [Bookmark] {
        guard !tokens.isEmpty, limit > 0 else { return [] }
        let index = currentIndex
        var seen = Set<String>()
        var result: [Bookmark] = []
        for (position, haystack) in index.haystacks.enumerated() where tokens.allSatisfy(haystack.contains) {
            let entry = index.pages[position]
            guard let url = entry.bookmark.url, seen.insert(Bookmark.key(for: url)).inserted else { continue }
            result.append(entry.bookmark)
            if result.count == limit { break }
        }
        return result
    }

    private struct Index {
        var pages: [Entry] = []
        /// Lowercased "title address" per page, in step with `pages`.
        var haystacks: [String] = []
        var keys: Set<String> = []
        var hosts: Set<String> = []
    }

    private var currentIndex: Index {
        // Reading `roots` keeps observers of `pages` and `contains` subscribed to changes.
        let roots = roots
        if let index { return index }
        var built = Index()
        func walk(_ bookmarks: [Bookmark], path: String) {
            for bookmark in bookmarks {
                if bookmark.isFolder {
                    walk(bookmark.children, path: path.isEmpty ? bookmark.displayTitle : "\(path) › \(bookmark.displayTitle)")
                } else {
                    built.pages.append(Entry(bookmark: bookmark, folderPath: path))
                    built.haystacks.append("\(bookmark.title) \(bookmark.url?.absoluteString ?? "")".lowercased())
                    if let url = bookmark.url {
                        built.keys.insert(Bookmark.key(for: url))
                        built.hosts.insert(HistoryStore.normalizedHost(of: url))
                    }
                }
            }
        }
        walk(roots, path: "")
        index = built
        return built
    }

    private func setRoots(_ newRoots: [Bookmark]) {
        roots = newRoots
        index = nil
        save()
    }

    // MARK: Changing

    /// Bookmarks a page at the top level. A page that is already bookmarked is left where it is.
    func add(url: URL, title: String) {
        guard !contains(url) else { return }
        setRoots(roots + [.page(title.trimmingCharacters(in: .whitespacesAndNewlines), url)])
    }

    /// Removes every bookmark for `url`, wherever it is filed.
    func remove(url: URL) {
        let key = Bookmark.key(for: url)
        setRoots(Self.filtering(roots) { $0.url.map(Bookmark.key) != key })
    }

    func remove(ids: Set<UUID>) {
        setRoots(Self.filtering(roots) { !ids.contains($0.id) })
    }

    /// Adds the page if it isn't bookmarked, removes it if it is. Returns whether it is bookmarked now.
    @discardableResult
    func toggle(url: URL, title: String) -> Bool {
        if contains(url) {
            remove(url: url)
            return false
        }
        add(url: url, title: title)
        return true
    }

    /// Files an imported tree under one folder. Importing from the same place again replaces that
    /// folder instead of piling up copies. Returns the number of pages imported.
    @discardableResult
    func importFolder(named name: String, children: [Bookmark]) -> Int {
        let folder = Bookmark.folder(name, Bookmark.cleaned(children))
        // Nothing came in: an earlier import's folder stays as it is, with whatever the user has
        // since added to it, rather than being replaced by nothing.
        guard !folder.children.isEmpty else { return 0 }
        let others = roots.filter { !($0.isFolder && $0.title == name) }
        setRoots(others + [folder])
        return folder.pageCount
    }

    func removeAll() {
        setRoots([])
    }

    // MARK: Private

    /// Keeps the bookmarks `isIncluded` accepts. Folders stay even when emptied; the user made them.
    private static func filtering(_ bookmarks: [Bookmark], _ isIncluded: (Bookmark) -> Bool) -> [Bookmark] {
        bookmarks.compactMap { bookmark in
            guard isIncluded(bookmark) else { return nil }
            var bookmark = bookmark
            bookmark.children = filtering(bookmark.children, isIncluded)
            return bookmark
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(roots) else { return }
        DataFile.write(data, to: fileURL)
    }
}
