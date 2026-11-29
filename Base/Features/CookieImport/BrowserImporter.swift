import Foundation

/// What can be brought over from another browser.
nonisolated enum ImportKind: String, CaseIterable, Identifiable, Sendable {
    case spaces, bookmarks, history, cookies

    var id: String { rawValue }

    /// What a browser has: only Arc has spaces to bring over.
    static func available(for source: CookieSource?) -> [ImportKind] {
        allCases.filter { $0 != .spaces || source?.browserID == "arc" }
    }

    var title: String {
        switch self {
        case .spaces: "Spaces"
        case .bookmarks: "Bookmarks"
        case .history: "History"
        case .cookies: "Cookies"
        }
    }

    var detail: String {
        switch self {
        case .spaces: "Each space with its pinned tabs, folders, tabs and favorites"
        case .bookmarks: "Saved pages"
        case .history: "Pages you visited, for address suggestions"
        case .cookies: "Stay signed in to your sites"
        }
    }

    var symbol: String {
        switch self {
        case .spaces: "square.stack"
        case .bookmarks: "star"
        case .history: "clock"
        case .cookies: "key"
        }
    }
}

/// Reads a browser profile's bookmarks and history off the main actor. Cookies have their own importer.
nonisolated enum BrowserImporter {
    /// The most recent pages are the useful ones; older history only slows searching down.
    static let historyLimit = 20_000

    @concurrent
    static func readBookmarks(_ source: CookieSource) async throws -> [Bookmark] {
        let directory = source.profileDirectory
        switch source.format {
        case .chromium:
            guard let data = try readIfPresent(directory.appending(path: "Bookmarks")) else { return [] }
            return try ChromiumBookmarkReader.read(data)
        case .firefox:
            let database = directory.appending(path: "places.sqlite")
            guard FileManager.default.fileExists(atPath: database.path) else { return [] }
            return try TemporaryCopy.withCopy(of: database, FirefoxBookmarkReader.read(databaseAt:))
        case .safari:
            return try SafariBookmarkReader.read(try protectedData(at: directory.appending(path: "Bookmarks.plist")))
        }
    }

    /// Arc's spaces and favorites for the chosen profile: the ones its cookies sign in.
    @concurrent
    static func readArcSidebar(_ source: CookieSource) async throws -> ArcSidebar {
        // `<Application Support>/Arc/StorableSidebar.json`, two levels above `User Data/<Profile>`.
        let directory = source.profileDirectory
        let file = directory.deletingLastPathComponent().deletingLastPathComponent().appending(path: "StorableSidebar.json")
        guard source.browserID == "arc", let data = try readIfPresent(file) else { return ArcSidebar() }
        return try ArcSidebarReader.read(data).profile(directory.lastPathComponent)
    }

    /// A browser that never saved any bookmarks has no file: that is none. A file that is there
    /// but can't be read is an error, not an empty list (which would replace an earlier import).
    private static func readIfPresent(_ file: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    @concurrent
    static func readHistory(_ source: CookieSource) async throws -> [ImportedVisit] {
        let directory = source.profileDirectory
        let limit = historyLimit
        switch source.format {
        case .chromium:
            let database = directory.appending(path: "History")
            guard FileManager.default.fileExists(atPath: database.path) else { return [] }
            return try TemporaryCopy.withCopy(of: database) { try ChromiumHistoryReader.read(databaseAt: $0, limit: limit) }
        case .firefox:
            let database = directory.appending(path: "places.sqlite")
            guard FileManager.default.fileExists(atPath: database.path) else { return [] }
            return try TemporaryCopy.withCopy(of: database) { try FirefoxHistoryReader.read(databaseAt: $0, limit: limit) }
        case .safari:
            let database = directory.appending(path: "History.db")
            return try protecting(database) {
                try TemporaryCopy.withCopy(of: database) { try SafariHistoryReader.read(databaseAt: $0, limit: limit) }
            }
        }
    }

    /// The icons the browser keeps for `pages` and their sites. Safari keeps its icons in a cache of
    /// its own making; its pages get theirs as they are opened, as other new pages do.
    @concurrent
    static func readFavicons(_ source: CookieSource, pages: [URL]) async throws -> ImportedFavicons {
        guard !pages.isEmpty else { return ImportedFavicons() }
        let directory = source.profileDirectory
        switch source.format {
        case .chromium:
            let database = directory.appending(path: "Favicons")
            guard FileManager.default.fileExists(atPath: database.path) else { return ImportedFavicons() }
            return try TemporaryCopy.withCopy(of: database) { try FaviconReader.readChromium(databaseAt: $0, pages: pages) }
        case .firefox:
            let database = directory.appending(path: "favicons.sqlite")
            guard FileManager.default.fileExists(atPath: database.path) else { return ImportedFavicons() }
            return try TemporaryCopy.withCopy(of: database) { try FaviconReader.readFirefox(databaseAt: $0, pages: pages) }
        case .safari:
            return ImportedFavicons()
        }
    }

    /// The name of the folder imported bookmarks are filed under.
    static func folderName(for source: CookieSource) -> String {
        ["Default", ""].contains(source.profileName)
            ? "Imported from \(source.browserName)"
            : "Imported from \(source.browserName) (\(source.profileName))"
    }

    // MARK: Safari's protected files

    private static func protectedData(at url: URL) throws -> Data {
        try protecting(url) { try Data(contentsOf: url) }
    }

    /// Safari's folder is off limits without Full Disk Access; say so instead of "file not found".
    private static func protecting<T>(_ url: URL, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as CookieImportError {
            if case .databaseNotFound = error, !CookieImporter.hasFullDiskAccess(probing: url) { throw CookieImportError.fullDiskAccessRequired }
            throw error
        } catch {
            let code = (error as NSError).code
            let denied = [NSFileReadNoPermissionError, NSFileReadNoSuchFileError].contains(code) && !CookieImporter.hasFullDiskAccess(probing: url)
            let posixDenied = ((error as NSError).underlyingErrors.first as? POSIXError)?.code == .EPERM
            if denied || posixDenied || code == NSFileReadNoPermissionError { throw CookieImportError.fullDiskAccessRequired }
            throw CookieImportError.database(error.localizedDescription)
        }
    }
}
