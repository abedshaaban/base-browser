import Foundation
import os
import SQLite3

/// A page visit read from another browser's history.
nonisolated struct ImportedVisit: Sendable, Hashable {
    var url: URL
    var title: String
    var visitCount: Int
    var lastVisitedAt: Date
}

nonisolated struct HistoryEntry: Identifiable, Hashable, Sendable {
    var id: String { url.absoluteString }
    var url: URL
    var title: String
    var lastVisitedAt: Date
    var visitCount: Int

    var displayTitle: String { title.isEmpty ? (url.host() ?? url.absoluteString) : title }
}

/// Browsing history in SQLite (`history.sqlite`), one row per (profile, url).
/// All database access happens on a private serial queue; writes are fire-and-forget.
nonisolated final class HistoryStore: @unchecked Sendable {
    static let shared = HistoryStore()

    private let queue = DispatchQueue(label: "base.history", qos: .userInitiated)
    private let databaseURL: URL
    private var db: OpaquePointer?
    /// Compiled statements by their SQL, reused across calls (an import runs the same one 20,000 times).
    private var statements: [String: OpaquePointer] = [:]

    init(databaseURL: URL = HistoryStore.defaultDatabaseURL) {
        self.databaseURL = databaseURL
    }

    static var defaultDatabaseURL: URL {
        AppPaths.supportDirectory.appending(path: "history.sqlite")
    }

    // MARK: Writing

    func record(url: URL, title: String, profileID: UUID) {
        guard let url = Self.storable(url) else { return }
        let values: [SQLValue] = [
            .text(profileID.uuidString), .text(url.absoluteString), .text(Self.normalizedHost(of: url)),
            .text(title), .double(Date.now.timeIntervalSince1970),
        ]
        queue.async { [self] in
            execute("""
                INSERT INTO visits (profile_id, url, host, title, visit_count, last_visited_at)
                VALUES (?, ?, ?, ?, 1, ?)
                ON CONFLICT(profile_id, url) DO UPDATE SET
                    visit_count = visit_count + 1,
                    last_visited_at = excluded.last_visited_at,
                    title = CASE WHEN excluded.title <> '' THEN excluded.title ELSE visits.title END
                """, values)
        }
    }

    /// Adds visits read from another browser. A page already in the history keeps the larger visit
    /// count and the later date, so importing twice changes nothing. Returns once the rows are written.
    func importVisits(_ visits: [ImportedVisit], profileID: UUID) async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                execute("BEGIN", [])
                for visit in visits {
                    guard let url = Self.storable(visit.url) else { continue }
                    execute("""
                        INSERT INTO visits (profile_id, url, host, title, visit_count, last_visited_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(profile_id, url) DO UPDATE SET
                            visit_count = MAX(visits.visit_count, excluded.visit_count),
                            last_visited_at = MAX(visits.last_visited_at, excluded.last_visited_at),
                            title = CASE WHEN visits.title <> '' THEN visits.title ELSE excluded.title END
                        """, [
                            .text(profileID.uuidString), .text(url.absoluteString), .text(Self.normalizedHost(of: url)),
                            .text(visit.title), .double(Double(max(visit.visitCount, 1))), .double(visit.lastVisitedAt.timeIntervalSince1970),
                        ])
                }
                execute("COMMIT", [])
                continuation.resume()
            }
        }
    }

    func delete(url: URL, profileID: UUID) {
        queue.async { [self] in
            execute("DELETE FROM visits WHERE profile_id = ? AND url = ?", [.text(profileID.uuidString), .text(url.absoluteString)])
        }
    }

    func clear(profileID: UUID) {
        queue.async { [self] in
            execute("DELETE FROM visits WHERE profile_id = ?", [.text(profileID.uuidString)])
            truncateLog()
        }
    }

    func clearAll() {
        queue.async { [self] in
            execute("DELETE FROM visits", [])
            execute("VACUUM", [])
            truncateLog()
        }
    }

    /// Waits for queued writes and closes the database. Called when the app quits, so the last
    /// pages visited aren't lost; the store reopens by itself if it is used again.
    func flush() {
        queue.sync {
            statements.values.forEach { sqlite3_finalize($0) }
            statements = [:]
            sqlite3_close(db)
            db = nil
        }
    }

    /// The address as history keeps it: web pages and files only, and never with a user name or
    /// password in it (`https://user:secret@host/`).
    static func storable(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        guard url.user() != nil || url.password() != nil, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.user = nil
        components.password = nil
        return components.url
    }

    // MARK: Reading

    /// Synchronous search; fine for small limits, prefer `results(matching:)` from the UI.
    func search(_ query: String, profileID: UUID? = nil, limit: Int = 8) -> [HistoryEntry] {
        queue.sync { runSearch(query, profileID: profileID, limit: limit) }
    }

    /// Entries matching `query` (all tokens, against url and title), ranked by frecency with
    /// host-prefix matches boosted. An empty query returns the most recent visits.
    ///
    /// Cancelling the calling task skips a search that hasn't started yet, so fast typing doesn't
    /// queue up one full scan per keystroke.
    func results(matching query: String, profileID: UUID? = nil, limit: Int = 8) async -> [HistoryEntry] {
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let skip = isCancelled.withLock { $0 }
                    continuation.resume(returning: skip ? [] : runSearch(query, profileID: profileID, limit: limit))
                }
            }
        } onCancel: {
            isCancelled.withLock { $0 = true }
        }
    }

    /// Whether the profile has been to any page on `host` (as `normalizedHost` gives it).
    func hasVisited(host: String, profileID: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var found = false
                query("SELECT 1 FROM visits WHERE profile_id = ? AND host = ? LIMIT 1", [.text(profileID.uuidString), .text(host)]) { _ in
                    found = true
                }
                continuation.resume(returning: found)
            }
        }
    }

    static func normalizedHost(of url: URL) -> String {
        let host = url.host()?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Private

    private enum SQLValue {
        case text(String)
        case double(Double)
    }

    private func runSearch(_ rawQuery: String, profileID: UUID?, limit: Int) -> [HistoryEntry] {
        let tokens = rawQuery.lowercased().split(whereSeparator: \.isWhitespace).prefix(8).map(String.init)
        let now = Date.now.timeIntervalSince1970

        var clauses: [String] = []
        var values: [SQLValue] = []
        if let profileID {
            clauses.append("profile_id = ?")
            values.append(.text(profileID.uuidString))
        }
        for token in tokens {
            clauses.append(#"(url LIKE ? ESCAPE '\' OR title LIKE ? ESCAPE '\')"#)
            let pattern = "%" + Self.escapeLike(token) + "%"
            values += [.text(pattern), .text(pattern)]
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let order: String
        if tokens.isEmpty {
            order = "ORDER BY last_visited_at DESC LIMIT \(limit * (profileID == nil ? 4 : 1))"
        } else {
            // Coarse frecency to pick candidates; refined below.
            order = "ORDER BY visit_count / (1.0 + (? - last_visited_at) / 604800.0) DESC LIMIT \(min(max(limit * 25, 200), 2_000))"
            values.append(.double(now))
        }

        var rows: [(entry: HistoryEntry, host: String)] = []
        query("SELECT url, title, host, visit_count, last_visited_at FROM visits \(whereClause) \(order)", values) { statement in
            guard let url = Self.text(statement, 0).flatMap(URL.init(string:)) else { return }
            let entry = HistoryEntry(
                url: url,
                title: Self.text(statement, 1) ?? "",
                lastVisitedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                visitCount: Int(sqlite3_column_int64(statement, 3))
            )
            rows.append((entry, Self.text(statement, 2) ?? ""))
        }

        if tokens.isEmpty { return Self.unique(rows.map(\.entry), limit: limit) }

        let needle = Self.stripScheme(tokens.joined(separator: " "))
        let ranked = rows.map { row -> (HistoryEntry, Double) in
            let age = now - row.entry.lastVisitedAt.timeIntervalSince1970
            let day = 86_400.0
            let weight: Double = age < 4 * day ? 100 : age < 14 * day ? 70 : age < 31 * day ? 50 : age < 90 * day ? 30 : 10
            var score = Double(row.entry.visitCount) * weight
            if row.host.hasPrefix(needle) {
                score *= 6
                if row.entry.url.path().count <= 1 { score *= 2 }
            } else if row.entry.title.lowercased().hasPrefix(needle) || row.host.contains("." + needle) {
                score *= 2
            }
            return (row.entry, score)
        }
        return Self.unique(ranked.sorted { $0.1 > $1.1 }.map(\.0), limit: limit)
    }

    /// Keeps the first entry per URL (the same page can be in several profiles).
    private static func unique(_ entries: [HistoryEntry], limit: Int) -> [HistoryEntry] {
        var seen = Set<URL>()
        var result: [HistoryEntry] = []
        for entry in entries where result.count < limit && seen.insert(entry.url).inserted {
            result.append(entry)
        }
        return result
    }

    private func openIfNeeded() -> OpaquePointer? {
        if let db { return db }
        try? FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            NSLog("Base: failed to open history database")
            sqlite3_close(handle)
            return nil
        }
        // secure_delete: removed rows are overwritten, so cleared history isn't left in the file.
        let schema = """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS visits (
                profile_id TEXT NOT NULL,
                url TEXT NOT NULL,
                host TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                visit_count INTEGER NOT NULL DEFAULT 1,
                last_visited_at REAL NOT NULL,
                PRIMARY KEY (profile_id, url)
            );
            CREATE INDEX IF NOT EXISTS visits_recent ON visits (profile_id, last_visited_at DESC);
            CREATE INDEX IF NOT EXISTS visits_host ON visits (profile_id, host);
            """
        if sqlite3_exec(handle, schema, nil, nil, nil) != SQLITE_OK {
            NSLog("Base: failed to set up history schema: \(String(cString: sqlite3_errmsg(handle)))")
        }
        db = handle
        return handle
    }

    private func execute(_ sql: String, _ values: [SQLValue]) {
        query(sql, values) { _ in }
    }

    /// Deleted rows also sit in the write-ahead log until it is folded back into the database.
    private func truncateLog() {
        execute("PRAGMA wal_checkpoint(TRUNCATE)", [])
    }

    private func prepared(_ sql: String, in db: OpaquePointer) -> OpaquePointer? {
        if let statement = statements[sql] { return statement }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            NSLog("Base: history query failed: \(String(cString: sqlite3_errmsg(db)))")
            return nil
        }
        // Searches differ by word count and limit, so the set stays small; start over if it doesn't.
        if statements.count >= 64 {
            statements.values.forEach { sqlite3_finalize($0) }
            statements = [:]
        }
        statements[sql] = statement
        return statement
    }

    private func query(_ sql: String, _ values: [SQLValue], row: (OpaquePointer) -> Void) {
        guard let db = openIfNeeded(), let statement = prepared(sql, in: db) else { return }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            switch value {
            case .text(let string): sqlite3_bind_text(statement, Int32(index + 1), string, -1, transient)
            case .double(let number): sqlite3_bind_double(statement, Int32(index + 1), number)
            }
        }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW { row(statement); continue }
            if result != SQLITE_DONE { NSLog("Base: history step failed: \(String(cString: sqlite3_errmsg(db)))") }
            break
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private static func escapeLike(_ string: String) -> String {
        string.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    static func stripScheme(_ string: String) -> String {
        var result = string.lowercased()
        for prefix in ["https://", "http://", "www."] where result.hasPrefix(prefix) {
            result.removeFirst(prefix.count)
        }
        return result
    }
}
