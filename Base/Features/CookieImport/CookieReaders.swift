import Foundation

// MARK: Chromium

nonisolated enum ChromiumCookieReader {
    /// Seconds between 1601-01-01 (Windows/Chrome epoch) and 1970-01-01.
    static let epochOffset: TimeInterval = 11_644_473_600

    /// Chrome stores times as microseconds since 1601-01-01; 0 means "session cookie".
    static func date(fromChromeTime microseconds: Int64) -> Date? {
        guard microseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(microseconds) / 1_000_000 - epochOffset)
    }

    static func sameSite(_ raw: Int64) -> ImportedCookie.SameSite {
        switch raw {
        case 0: .none
        case 1: .lax
        case 2: .strict
        default: .unspecified
        }
    }

    /// Reads an (already copied) Chromium `Cookies` DB. `password` is called lazily, only if
    /// encrypted values are present, so plaintext-only DBs never touch the keychain.
    static func read(databaseAt url: URL, password: () throws -> Data) throws -> CookieReadResult {
        let db = try SQLiteDatabase(url: url)
        var schemaVersion = 0
        try db.query("SELECT value FROM meta WHERE key = 'version'") { schemaVersion = Int($0.text(at: 0)) ?? 0 }

        let columns = try db.columns(of: "cookies")
        let secure = columns.contains("is_secure") ? "is_secure" : "secure"
        let httpOnly = columns.contains("is_httponly") ? "is_httponly" : "httponly"
        let sameSite = columns.contains("samesite") ? "samesite" : "-1"
        // Partitioned (CHIPS) cookies belong to a specific top-level site; skip them.
        let unpartitioned = columns.contains("top_frame_site_key") ? "WHERE top_frame_site_key = ''" : ""
        let sql = """
            SELECT host_key, name, value, encrypted_value, path, expires_utc,
                   \(secure) AS secure, \(httpOnly) AS httponly, \(sameSite) AS samesite
            FROM cookies \(unpartitioned)
            """

        var key: Data?
        var result = CookieReadResult()
        try db.query(sql) { row in
            let host = row.text("host_key")
            var raw = row.blob("encrypted_value")
            if raw.isEmpty {
                raw = Data(row.text("value").utf8)
            } else if ChromiumCookieCrypto.isEncrypted(raw) {
                let derived = try key ?? ChromiumCookieCrypto.deriveKey(password: password())
                key = derived
                guard let plain = ChromiumCookieCrypto.decrypt(raw, key: derived, host: host, schemaVersion: schemaVersion) else {
                    result.unreadable += 1
                    return
                }
                raw = plain
            }
            guard let value = String(data: raw, encoding: .utf8) else {
                result.unreadable += 1
                return
            }
            result.cookies.append(ImportedCookie(
                name: row.text("name"),
                value: value,
                domain: host,
                path: row.text("path"),
                expires: date(fromChromeTime: row.int64("expires_utc")),
                isSecure: row.int64("secure") != 0,
                isHTTPOnly: row.int64("httponly") != 0,
                sameSite: Self.sameSite(row.int64("samesite"))
            ))
        }
        return result
    }
}

// MARK: Firefox

nonisolated enum FirefoxCookieReader {
    /// Firefox ≤141 stored `expiry` in seconds; Firefox 142 (schema 16) switched to milliseconds.
    /// Any value past year ~5138 in seconds must be milliseconds, so decide by magnitude.
    static func expiryDate(_ raw: Int64) -> Date? {
        guard raw > 0 else { return nil }
        let seconds = raw > 100_000_000_000 ? Double(raw) / 1000 : Double(raw)
        return Date(timeIntervalSince1970: min(seconds, Date.distantFuture.timeIntervalSince1970))
    }

    static func sameSite(_ raw: Int64) -> ImportedCookie.SameSite {
        switch raw {
        case 0: .none
        case 1: .lax
        case 2: .strict
        default: .unspecified
        }
    }

    static func read(databaseAt url: URL) throws -> CookieReadResult {
        let db = try SQLiteDatabase(url: url)
        let columns = try db.columns(of: "moz_cookies")
        let httpOnly = columns.contains("isHttpOnly") ? "isHttpOnly" : "0"
        let sameSite = columns.contains("sameSite") ? "sameSite" : "-1"
        // Only the default container; container / partitioned cookies carry origin attributes.
        let defaultContainer = columns.contains("originAttributes") ? "WHERE originAttributes = ''" : ""
        let sql = """
            SELECT host, name, value, path, expiry, isSecure AS secure,
                   \(httpOnly) AS httponly, \(sameSite) AS samesite
            FROM moz_cookies \(defaultContainer)
            """
        var result = CookieReadResult()
        try db.query(sql) { row in
            result.cookies.append(ImportedCookie(
                name: row.text("name"),
                value: row.text("value"),
                domain: row.text("host"),
                path: row.text("path"),
                expires: expiryDate(row.int64("expiry")),
                isSecure: row.int64("secure") != 0,
                isHTTPOnly: row.int64("httponly") != 0,
                sameSite: Self.sameSite(row.int64("samesite"))
            ))
        }
        return result
    }
}

// MARK: Safari

/// Parser for Safari's `Cookies.binarycookies`:
///
///     "cook" | pageCount (u32 BE) | pageSize (u32 BE) × pageCount | pages… | checksum + plist footer
///     page:   00 00 01 00 | cookieCount (u32 LE) | cookieOffset (u32 LE) × count | 00 00 00 00 | records…
///     record: size | ? | flags | ? | domain/name/path/value offsets | 8 bytes | expiry | creation
///             (all u32 LE; offsets relative to the record; dates are Float64 LE seconds since 2001;
///              strings are NUL-terminated; flags: 0x1 secure, 0x4 HttpOnly)
nonisolated enum SafariBinaryCookies {
    static func parse(_ data: Data) throws -> CookieReadResult {
        let bytes = [UInt8](data)
        var reader = ByteReader(bytes: bytes)
        guard try reader.bytes(4) == Array("cook".utf8) else { throw CookieImportError.invalidFormat("missing 'cook' signature") }
        let pageCount = Int(try reader.uint32(bigEndian: true))
        // Each page needs a size entry; a count the file has no room for is garbage, not a reason
        // to reserve gigabytes.
        guard pageCount <= (bytes.count - reader.offset) / 4 else { throw CookieImportError.invalidFormat("impossible page count") }
        let pageSizes = try (0..<pageCount).map { _ in Int(try reader.uint32(bigEndian: true)) }

        var result = CookieReadResult()
        var pageStart = reader.offset
        for size in pageSizes {
            guard pageStart + size <= bytes.count else { throw CookieImportError.invalidFormat("truncated page") }
            try parsePage(Array(bytes[pageStart..<pageStart + size]), into: &result)
            pageStart += size
        }
        return result
    }

    private static func parsePage(_ page: [UInt8], into result: inout CookieReadResult) throws {
        var reader = ByteReader(bytes: page)
        guard try reader.bytes(4) == [0, 0, 1, 0] else { throw CookieImportError.invalidFormat("bad page signature") }
        let count = Int(try reader.uint32())
        guard count <= (page.count - reader.offset) / 4 else { throw CookieImportError.invalidFormat("impossible cookie count") }
        let offsets = try (0..<count).map { _ in Int(try reader.uint32()) }
        for offset in offsets {
            do {
                result.cookies.append(try parseRecord(page, at: offset))
            } catch {
                result.unreadable += 1
            }
        }
    }

    private static func parseRecord(_ page: [UInt8], at start: Int) throws -> ImportedCookie {
        var reader = ByteReader(bytes: page, offset: start)
        let size = Int(try reader.uint32())
        // A cookie is a few kilobytes at most; anything far bigger is not one.
        guard size <= maxRecordSize, start + size <= page.count else { throw CookieImportError.invalidFormat("truncated record") }
        let record = Array(page[start..<start + size])
        reader = ByteReader(bytes: record, offset: 4)
        _ = try reader.uint32()
        let flags = try reader.uint32()
        _ = try reader.uint32()
        let domainOffset = Int(try reader.uint32())
        let nameOffset = Int(try reader.uint32())
        let pathOffset = Int(try reader.uint32())
        let valueOffset = Int(try reader.uint32())
        _ = try reader.bytes(8)
        let expiry = try reader.float64()

        return ImportedCookie(
            name: try cString(record, at: nameOffset),
            value: try cString(record, at: valueOffset),
            domain: try cString(record, at: domainOffset),
            path: try cString(record, at: pathOffset),
            expires: expiry > 0 ? Date(timeIntervalSinceReferenceDate: expiry) : nil,
            isSecure: flags & 0x1 != 0,
            isHTTPOnly: flags & 0x4 != 0
        )
    }

    static let maxRecordSize = 64 * 1024

    private static func cString(_ bytes: [UInt8], at offset: Int) throws -> String {
        guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0),
              let string = String(bytes: bytes[offset..<end], encoding: .utf8) else {
            throw CookieImportError.invalidFormat("bad string")
        }
        return string
    }

    private struct ByteReader {
        let bytes: [UInt8]
        var offset = 0

        mutating func bytes(_ count: Int) throws -> [UInt8] {
            guard offset + count <= bytes.count else { throw CookieImportError.invalidFormat("unexpected end of data") }
            defer { offset += count }
            return Array(bytes[offset..<offset + count])
        }

        mutating func uint32(bigEndian: Bool = false) throws -> UInt32 {
            let b = try bytes(4).map(UInt32.init)
            return bigEndian
                ? b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]
                : b[3] << 24 | b[2] << 16 | b[1] << 8 | b[0]
        }

        mutating func float64() throws -> Double {
            let b = try bytes(8)
            let bits = b.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
            return Double(bitPattern: bits)
        }
    }
}
