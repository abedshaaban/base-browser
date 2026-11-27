import Foundation

// Readers for other browsers' bookmark files. Each returns the tree as the browser shows it;
// `BookmarkStore.importFolder` tidies it (web pages only, no empty folders).

// MARK: Chromium (Chrome, Brave, Edge, Dia, Vivaldi, Opera)

nonisolated enum ChromiumBookmarkReader {
    /// Parses a profile's `Bookmarks` file (JSON). The bookmarks bar comes first, as in the browser.
    static func read(_ data: Data) throws -> [Bookmark] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else {
            throw CookieImportError.invalidFormat("not a Chromium bookmarks file")
        }
        var result = children(of: roots["bookmark_bar"], depth: 0)
        for (key, name) in [("other", "Other Bookmarks"), ("synced", "Mobile Bookmarks")] {
            let nested = children(of: roots[key], depth: 0)
            if !nested.isEmpty { result.append(.folder(name, nested)) }
        }
        return result
    }

    private static func children(of node: Any?, depth: Int) -> [Bookmark] {
        guard depth < 40, let items = (node as? [String: Any])?["children"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            let name = item["name"] as? String ?? ""
            if item["type"] as? String == "folder" { return .folder(name, children(of: item, depth: depth + 1)) }
            guard let url = (item["url"] as? String).flatMap(URL.init(string:)) else { return nil }
            return .page(name, url)
        }
    }
}

// MARK: Arc

nonisolated enum ArcSidebarReader {
    /// More entries than anyone's sidebar holds.
    static let maxNodes = 50_000

    /// Arc has no bookmarks; what people keep are pinned tabs, per space. `StorableSidebar.json`
    /// lists them, so each space becomes a folder (with Arc's own folders inside), plus the favorites row.
    static func read(_ data: Data) throws -> [Bookmark] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = (json["sidebar"] as? [String: Any])?["containers"] as? [Any],
              let container = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["items"] != nil }) else {
            throw CookieImportError.invalidFormat("not an Arc sidebar file")
        }
        // `items` alternates ids and objects; only the objects matter.
        var items: [String: [String: Any]] = [:]
        for case let item as [String: Any] in container["items"] as? [Any] ?? [] {
            if let id = item["id"] as? String { items[id] = item }
        }

        // The file names children by id, so a damaged one can loop or list a folder under itself many
        // times over: don't follow an id that is already being read, and stop at a sane total.
        var open: Set<String> = []
        var budget = maxNodes
        func node(_ id: String, depth: Int) -> Bookmark? {
            guard depth < 40, budget > 0, !open.contains(id), let item = items[id] else { return nil }
            budget -= 1
            open.insert(id)
            defer { open.remove(id) }
            let data = item["data"] as? [String: Any] ?? [:]
            let title = item["title"] as? String
            if let tab = data["tab"] as? [String: Any] {
                guard let url = (tab["savedURL"] as? String).flatMap(URL.init(string:)) else { return nil }
                return .page(title ?? tab["savedTitle"] as? String ?? "", url)
            }
            let children = (item["childrenIds"] as? [String] ?? []).compactMap { node($0, depth: depth + 1) }
            return .folder(title ?? "Folder", children)
        }

        var result: [Bookmark] = []
        let favorites = (container["topAppsContainerIDs"] as? [Any] ?? [])
            .compactMap { $0 as? String }
            .flatMap { node($0, depth: 0)?.children ?? [] }
        if !favorites.isEmpty { result.append(.folder("Favorites", favorites)) }

        for case let space as [String: Any] in container["spaces"] as? [Any] ?? [] {
            // containerIDs reads ["unpinned", <id>, "pinned", <id>].
            let ids = space["containerIDs"] as? [Any] ?? []
            guard let marker = ids.firstIndex(where: { $0 as? String == "pinned" }), ids.indices.contains(marker + 1),
                  let pinnedID = ids[marker + 1] as? String, let pinned = node(pinnedID, depth: 0), !pinned.children.isEmpty else { continue }
            result.append(.folder(space["title"] as? String ?? "Space", pinned.children))
        }
        return result
    }
}

// MARK: Safari

nonisolated enum SafariBookmarkReader {
    /// Parses `~/Library/Safari/Bookmarks.plist`.
    static func read(_ data: Data) throws -> [Bookmark] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CookieImportError.invalidFormat("not a Safari bookmarks file")
        }
        var result: [Bookmark] = []
        for child in children(of: root, depth: 0) {
            // Safari's Favorites bar is the top of the list, like a bookmarks bar.
            if child.isFolder, child.title == "Favorites" { result.insert(contentsOf: child.children, at: 0) } else { result.append(child) }
        }
        return result
    }

    private static let folderNames = ["BookmarksBar": "Favorites", "BookmarksMenu": "Bookmarks Menu", "com.apple.ReadingList": "Reading List"]

    private static func children(of node: [String: Any], depth: Int) -> [Bookmark] {
        guard depth < 40, let items = node["Children"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            switch item["WebBookmarkType"] as? String {
            case "WebBookmarkTypeList":
                let title = item["Title"] as? String ?? ""
                return .folder(folderNames[title] ?? title, children(of: item, depth: depth + 1))
            case "WebBookmarkTypeLeaf":
                guard let url = (item["URLString"] as? String).flatMap(URL.init(string:)) else { return nil }
                return .page((item["URIDictionary"] as? [String: Any])?["title"] as? String ?? "", url)
            default:
                return nil // "WebBookmarkTypeProxy": History and other placeholders
            }
        }
    }
}

// MARK: Firefox

nonisolated enum FirefoxBookmarkReader {
    /// Reads bookmarks from an (already copied) `places.sqlite`.
    static func read(databaseAt url: URL) throws -> [Bookmark] {
        struct Row {
            let id: Int64
            let type: Int64
            let title: String
            let url: String
        }
        let db = try SQLiteDatabase(url: url)
        var byParent: [Int64: [Row]] = [:]
        try db.query("""
            SELECT b.id, b.parent, b.type, COALESCE(b.title, '') AS title, COALESCE(p.url, '') AS url
            FROM moz_bookmarks b LEFT JOIN moz_places p ON b.fk = p.id
            ORDER BY b.parent, b.position
            """) { row in
            byParent[row.int64("parent"), default: []].append(
                Row(id: row.int64("id"), type: row.int64("type"), title: row.text("title"), url: row.text("url"))
            )
        }

        func children(of parent: Int64, depth: Int) -> [Bookmark] {
            guard depth < 40 else { return [] }
            return (byParent[parent] ?? []).compactMap { row in
                switch row.type {
                case 1: URL(string: row.url).map { .page(row.title, $0) }
                case 2: .folder(row.title, children(of: row.id, depth: depth + 1))
                default: nil // separators
                }
            }
        }

        // The root (parent 0) holds Firefox's fixed folders: menu, toolbar, unfiled, mobile.
        var result: [Bookmark] = []
        for root in byParent[0] ?? [] {
            // Tags are labels, not bookmarks: each one would come in as a folder of duplicates.
            for folder in children(of: root.id, depth: 0) where folder.title != "tags" {
                if folder.title == "toolbar" { result.insert(contentsOf: folder.children, at: 0) } else {
                    result.append(.folder(names[folder.title] ?? folder.title, folder.children))
                }
            }
        }
        return result
    }

    private static let names = ["menu": "Bookmarks Menu", "unfiled": "Other Bookmarks", "mobile": "Mobile Bookmarks"]
}
