import Foundation
import SQLite3

/// Minimal read-only wrapper around the system SQLite3 library.
nonisolated final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        // Read-write so a copied WAL can be checkpointed into the temp copy; we never write data.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw CookieImportError.database(message)
        }
    }

    deinit { sqlite3_close(handle) }

    /// Runs `sql` and calls `body` for each row.
    func query(_ sql: String, _ body: (Row) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CookieImportError.database(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        let row = Row(statement: statement!)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try body(row)
            case SQLITE_DONE: return
            default: throw CookieImportError.database(String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    func columns(of table: String) throws -> Set<String> {
        var names = Set<String>()
        try query("PRAGMA table_info(\(table))") { names.insert($0.text("name")) }
        return names
    }

    func intPragma(_ name: String) throws -> Int {
        var value = 0
        try query("PRAGMA \(name)") { value = Int($0.int64(at: 0)) }
        return value
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        private func index(of name: String) -> Int32 {
            for i in 0..<sqlite3_column_count(statement) where String(cString: sqlite3_column_name(statement, i)) == name {
                return i
            }
            preconditionFailure("No column \(name)")
        }

        func text(_ name: String) -> String { text(at: index(of: name)) }
        func int64(_ name: String) -> Int64 { int64(at: index(of: name)) }
        func blob(_ name: String) -> Data { blob(at: index(of: name)) }

        func text(at i: Int32) -> String {
            guard let pointer = sqlite3_column_text(statement, i) else { return "" }
            return String(cString: pointer)
        }

        func int64(at i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }

        func blob(at i: Int32) -> Data {
            let count = Int(sqlite3_column_bytes(statement, i))
            guard count > 0, let pointer = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: pointer, count: count)
        }
    }
}

/// Browsers keep their cookie DB open (and sometimes locked), so we read a private copy.
nonisolated enum TemporaryCopy {
    static func withCopy<T>(of url: URL, _ body: (URL) throws -> T) throws -> T {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw CookieImportError.databaseNotFound(url.path) }
        let dir = fm.temporaryDirectory.appending(path: "BaseCookieImport-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let copy = dir.appending(path: url.lastPathComponent)
        try fm.copyItem(at: url, to: copy)
        for suffix in ["-wal", "-shm", "-journal"] {
            let companion = URL(fileURLWithPath: url.path + suffix)
            if fm.fileExists(atPath: companion.path) {
                try? fm.copyItem(at: companion, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }
        return try body(copy)
    }
}
