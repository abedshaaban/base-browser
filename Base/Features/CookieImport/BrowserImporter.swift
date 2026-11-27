import Foundation

/// What can be brought over from another browser.
nonisolated enum ImportKind: String, CaseIterable, Identifiable, Sendable {
    case bookmarks, history, cookies

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bookmarks: "Bookmarks"
        case .history: "History"
        case .cookies: "Cookies"
        }
    }

    var detail: String {
        switch self {
        case .bookmarks: "Saved pages, or pinned tabs from Arc"
        case .history: "Pages you visited, for address suggestions"
        case .cookies: "Stay signed in to your sites"
        }
    }

    var symbol: String {
        switch self {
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
            var result: [Bookmark] = []
            if source.browserID == "arc" {
                // `<Application Support>/Arc/StorableSidebar.json`, two levels above `User Data/<Profile>`.
                let sidebar = directory.deletingLastPathComponent().deletingLastPathComponent().appending(path: "StorableSidebar.json")
                if let data = try readIfPresent(sidebar) { result += try ArcSidebarReader.read(data) }
            }
            if let data = try readIfPresent(directory.appending(path: "Bookmarks")) { result += try ChromiumBookmarkReader.read(data) }
            return result
        case .firefox:
            let database = directory.appending(path: "places.sqlite")
            guard FileManager.default.fileExists(atPath: database.path) else { return [] }
            return try TemporaryCopy.withCopy(of: database, FirefoxBookmarkReader.read(databaseAt:))
        case .safari:
            return try SafariBookmarkReader.read(try protectedData(at: directory.appending(path: "Bookmarks.plist")))
        }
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
