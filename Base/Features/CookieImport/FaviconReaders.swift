import Foundation

/// The icons another browser already keeps for the pages being imported, so imported tabs, bookmarks
/// and history show their icons before any of them is opened. Raw image data (PNG, ICO, …), turned
/// into Base's own small icons by `FaviconLoader`.
nonisolated struct ImportedFavicons: Sendable {
    /// By exact page address: two pages of one site can have different icons (a document and a
    /// spreadsheet on the same host).
    var pages: [String: Data] = [:]
    /// By site (`FaviconLoader.key`): the icon most of the site's pages use.
    var sites: [String: Data] = [:]

    var isEmpty: Bool { pages.isEmpty && sites.isEmpty }
}

/// Readers for other browsers' icon databases (already copied to a temporary file). Only the pages
/// asked for, and their sites, are read; nothing else in the file is kept.
nonisolated enum FaviconReader {
    /// Icons are drawn at 16 points: 32 pixels is sharp on Retina, a bigger one is scaled down, and
    /// a smaller one only when there is nothing else.
    static let preferredWidth = 32

    /// Chromium's `Favicons` (Chrome, Arc, Brave, Edge, …). Tab icons only, not touch icons. An icon
    /// is a row of `favicons`, with one bitmap per size.
    static func readChromium(databaseAt url: URL, pages: [URL]) throws -> ImportedFavicons {
        let db = try SQLiteDatabase(url: url)
        var matcher = Matcher(pages: pages)
        try db.query("""
            SELECT m.page_url AS page_url, m.icon_id AS icon_id
            FROM icon_mapping m JOIN favicons f ON f.id = m.icon_id WHERE f.icon_type = 1
            """) { matcher.add(page: $0.text("page_url"), icon: String($0.int64("icon_id"))) }
        var bitmaps = Bitmaps(wanted: matcher.icons)
        guard !bitmaps.wanted.isEmpty else { return ImportedFavicons() }
        try db.query("SELECT icon_id, width, image_data FROM favicon_bitmaps") { row in
            bitmaps.add(icon: String(row.int64("icon_id")), width: Int(row.int64("width"))) { row.blob("image_data") }
        }
        return matcher.result(bitmaps.best)
    }

    /// Firefox's `favicons.sqlite`. There an icon is an address, with one row per size, and a site's
    /// own /favicon.ico is kept apart from its pages: it stands in for a site none of whose pages
    /// named an icon.
    static func readFirefox(databaseAt url: URL, pages: [URL]) throws -> ImportedFavicons {
        let db = try SQLiteDatabase(url: url)
        var matcher = Matcher(pages: pages)
        try db.query("""
            SELECT p.page_url AS page_url, i.icon_url AS icon_url
            FROM moz_pages_w_icons p JOIN moz_icons_to_pages ip ON ip.page_id = p.id JOIN moz_icons i ON i.id = ip.icon_id
            """) { matcher.add(page: $0.text("page_url"), icon: $0.text("icon_url")) }
        try db.query("SELECT DISTINCT icon_url FROM moz_icons WHERE root = 1") {
            let address = $0.text("icon_url")
            matcher.add(siteIcon: address, icon: address)
        }
        var bitmaps = Bitmaps(wanted: matcher.icons)
        guard !bitmaps.wanted.isEmpty else { return ImportedFavicons() }
        try db.query("SELECT icon_url, width, data FROM moz_icons") { row in
            bitmaps.add(icon: row.text("icon_url"), width: Int(row.int64("width"))) { row.blob("data") }
        }
        return matcher.result(bitmaps.best)
    }

    /// Which icon each wanted page and site uses.
    private struct Matcher {
        let wantedPages: Set<String>
        let wantedSites: Set<String>
        private var pageIcons: [String: String] = [:]
        /// Per site, how many of its pages use each icon, and in what order the icons came up.
        private var siteCounts: [String: [String: (count: Int, order: Int)]] = [:]
        private var siteOwnIcons: [String: String] = [:]
        private var seen = 0

        init(pages: [URL]) {
            wantedPages = Set(pages.map(\.absoluteString))
            wantedSites = Set(pages.compactMap(FaviconLoader.key(for:)))
        }

        mutating func add(page: String, icon: String) {
            if wantedPages.contains(page), pageIcons[page] == nil { pageIcons[page] = icon }
            guard let key = FaviconLoader.key(for: URL(string: page)), wantedSites.contains(key) else { return }
            seen += 1
            siteCounts[key, default: [:]][icon, default: (0, seen)].count += 1
        }

        mutating func add(siteIcon address: String, icon: String) {
            guard let key = FaviconLoader.key(for: URL(string: address)), wantedSites.contains(key) else { return }
            siteOwnIcons[key] = icon
        }

        /// The icon most of a site's pages use (the first seen on a tie), else the site's own.
        private var siteIcons: [String: String] {
            var icons = siteOwnIcons
            for (key, counts) in siteCounts {
                let top = counts.max { ($0.value.count, -$0.value.order) < ($1.value.count, -$1.value.order) }
                if let top { icons[key] = top.key }
            }
            return icons
        }

        var icons: Set<String> { Set(pageIcons.values).union(siteIcons.values) }

        func result(_ images: [String: Data]) -> ImportedFavicons {
            ImportedFavicons(
                pages: pageIcons.compactMapValues { images[$0] },
                sites: siteIcons.compactMapValues { images[$0] }
            )
        }
    }

    /// The best of each wanted icon's sizes: `preferredWidth`, else the nearest bigger, else the
    /// biggest smaller one. Image data is only read for a size that is better than the one so far.
    private struct Bitmaps {
        let wanted: Set<String>
        private var chosen: [String: (width: Int, data: Data)] = [:]

        init(wanted: Set<String>) { self.wanted = wanted }

        mutating func add(icon: String, width: Int, data: () -> Data) {
            guard wanted.contains(icon) else { return }
            if let current = chosen[icon], Self.rank(current.width) <= Self.rank(width) { return }
            let bytes = data()
            guard !bytes.isEmpty, bytes.count <= FaviconLoader.maxBytes else { return }
            chosen[icon] = (width, bytes)
        }

        var best: [String: Data] { chosen.mapValues(\.data) }

        private static func rank(_ width: Int) -> Int {
            width >= preferredWidth ? width - preferredWidth : 100_000 + (preferredWidth - width)
        }
    }
}
