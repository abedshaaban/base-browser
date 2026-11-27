import Foundation
import SQLite3
import Testing
@testable import Base

/// All fixtures are synthetic; nothing here touches real browser data or the keychain.
struct CookieImportTests {
    // MARK: Crypto

    @Test func pbkdf2MatchesRFC6070Vector() {
        let key = ChromiumCookieCrypto.pbkdf2SHA1(password: Data("password".utf8), salt: Data("salt".utf8), iterations: 2, length: 20)
        #expect(key.hex == "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957")
    }

    @Test(arguments: [0, 23, 24])
    func decryptRoundTrip(schemaVersion: Int) throws {
        let key = ChromiumCookieCrypto.deriveKey(password: Data("synthetic-test-password".utf8))
        #expect(key.count == 16)
        let encrypted = ChromiumCookieCrypto.encrypt(Data("session=abc123".utf8), key: key, host: ".example.com", schemaVersion: schemaVersion)
        #expect(encrypted.starts(with: Data("v10".utf8)))
        let expectedLength = 3 + (schemaVersion >= 24 ? 48 : 16)
        #expect(encrypted.count == expectedLength)

        let plain = try #require(ChromiumCookieCrypto.decrypt(encrypted, key: key, host: ".example.com", schemaVersion: schemaVersion))
        #expect(String(decoding: plain, as: UTF8.self) == "session=abc123")
    }

    @Test func decryptRejectsWrongKeyOrHost() {
        let key = ChromiumCookieCrypto.deriveKey(password: Data("right".utf8))
        let other = ChromiumCookieCrypto.deriveKey(password: Data("wrong".utf8))
        let encrypted = ChromiumCookieCrypto.encrypt(Data("v".utf8), key: key, host: "a.com", schemaVersion: 24)
        let wrongKey = ChromiumCookieCrypto.decrypt(encrypted, key: other, host: "a.com", schemaVersion: 24)
        #expect(wrongKey.map { String(decoding: $0, as: UTF8.self) } != "v")
        #expect(ChromiumCookieCrypto.decrypt(encrypted, key: key, host: "b.com", schemaVersion: 24) == nil)
    }

    @Test func unprefixedValuesArePlaintext() {
        let key = ChromiumCookieCrypto.deriveKey(password: Data("x".utf8))
        #expect(ChromiumCookieCrypto.decrypt(Data("plain".utf8), key: key, host: "a.com", schemaVersion: 24) == Data("plain".utf8))
    }

    // MARK: Timestamps

    @Test func chromeTimestampConversion() {
        #expect(ChromiumCookieReader.date(fromChromeTime: 0) == nil)
        #expect(ChromiumCookieReader.date(fromChromeTime: 11_644_473_600_000_000) == Date(timeIntervalSince1970: 0))
        // 2024-01-01T00:00:00Z
        #expect(ChromiumCookieReader.date(fromChromeTime: 13_348_540_800_000_000) == Date(timeIntervalSince1970: 1_704_067_200))
    }

    @Test func firefoxExpiryHeuristic() {
        #expect(FirefoxCookieReader.expiryDate(0) == nil)
        #expect(FirefoxCookieReader.expiryDate(1_704_067_200) == Date(timeIntervalSince1970: 1_704_067_200))
        #expect(FirefoxCookieReader.expiryDate(1_704_067_200_000) == Date(timeIntervalSince1970: 1_704_067_200))
        #expect(FirefoxCookieReader.expiryDate(.max) != nil)
    }

    // MARK: Filters & conversion

    @Test func domainFilter() {
        let filter = DomainFilter("github.com, .google.com")
        func cookie(_ domain: String) -> ImportedCookie {
            ImportedCookie(name: "n", value: "v", domain: domain, path: "/", isSecure: false, isHTTPOnly: false)
        }
        #expect(filter.matches(cookie(".github.com")))
        #expect(filter.matches(cookie("api.github.com")))
        #expect(filter.matches(cookie("accounts.google.com")))
        #expect(!filter.matches(cookie("notgithub.com")))
        #expect(DomainFilter("  ").matches(cookie("anything.org")))
    }

    @Test func chromiumCookieConversion() throws {
        let expiry = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 30 * 86_400).rounded())
        let source = ImportedCookie(name: "sid", value: "42", domain: ".example.com", path: "/app", expires: expiry,
                                    isSecure: true, isHTTPOnly: true, sameSite: .lax)
        let cookie = CookieImporter.chromiumCookie(source)
        #expect(cookie.name == "sid" && cookie.value == "42")
        #expect(cookie.domain == ".example.com")
        #expect(cookie.path == "/app")
        #expect(cookie.isSecure)
        #expect(cookie.isHTTPOnly)
        #expect(cookie.sameSite == 2)
        #expect(cookie.expires == expiry)

        let session = CookieImporter.chromiumCookie(ImportedCookie(name: "a", value: "b", domain: "host.com", path: "", isSecure: false, isHTTPOnly: false))
        #expect(session.expires == nil)
        #expect(session.path == "/")
        #expect(session.sameSite == 0)
        // Chromium only takes "send everywhere" together with Secure.
        let insecureNone = ImportedCookie(name: "a", value: "b", domain: "host.com", path: "/", isSecure: false, isHTTPOnly: false, sameSite: .none)
        #expect(CookieImporter.chromiumCookie(insecureNone).sameSite == 0)
    }

    // MARK: Chromium SQLite reader

    @Test func chromiumReaderOnSyntheticDatabase() throws {
        let password = Data("synthetic".utf8)
        let key = ChromiumCookieCrypto.deriveKey(password: password)
        let url = FileManager.default.temporaryDirectory.appending(path: "chromium-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let encrypted = ChromiumCookieCrypto.encrypt(Data("secret".utf8), key: key, host: ".github.com", schemaVersion: 24)
        let garbage = Data("v10".utf8) + Data(repeating: 7, count: 16)
        try SQLiteFixture.write(to: url, """
            CREATE TABLE meta(key TEXT, value TEXT);
            INSERT INTO meta VALUES('version', '24');
            CREATE TABLE cookies(host_key TEXT, top_frame_site_key TEXT, name TEXT, value TEXT, encrypted_value BLOB,
                path TEXT, expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER, samesite INTEGER);
            INSERT INTO cookies VALUES('.github.com', '', 'user_session', '', X'\(encrypted.hex)', '/', 13348540800000000, 1, 1, 1);
            INSERT INTO cookies VALUES('example.com', '', 'plain', 'hello', X'', '/x', 0, 0, 0, -1);
            INSERT INTO cookies VALUES('broken.com', '', 'bad', '', X'\(garbage.hex)', '/', 0, 0, 0, 2);
            INSERT INTO cookies VALUES('embed.com', 'https://top.com', 'chips', 'p', X'', '/', 0, 1, 0, 0);
            """)

        var keychainCalls = 0
        let result = try TemporaryCopy.withCopy(of: url) { copy in
            try ChromiumCookieReader.read(databaseAt: copy) { keychainCalls += 1; return password }
        }
        #expect(keychainCalls == 1)
        #expect(result.unreadable == 1)
        #expect(result.cookies.count == 2)

        let github = try #require(result.cookies.first { $0.name == "user_session" })
        #expect(github.value == "secret")
        #expect(github.domain == ".github.com")
        #expect(github.isSecure && github.isHTTPOnly)
        #expect(github.sameSite == .lax)
        #expect(github.expires == Date(timeIntervalSince1970: 1_704_067_200))

        let plain = try #require(result.cookies.first { $0.name == "plain" })
        #expect(plain.value == "hello")
        #expect(plain.expires == nil)
        #expect(plain.sameSite == .unspecified)
    }

    @Test func plaintextChromiumDatabaseNeverAsksKeychain() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "chromium-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try SQLiteFixture.write(to: url, """
            CREATE TABLE meta(key TEXT, value TEXT);
            INSERT INTO meta VALUES('version', '20');
            CREATE TABLE cookies(host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT,
                expires_utc INTEGER, secure INTEGER, httponly INTEGER);
            INSERT INTO cookies VALUES('a.com', 'n', 'v', X'', '/', 0, 0, 0);
            """)
        let result = try ChromiumCookieReader.read(databaseAt: url) { Issue.record("keychain queried"); return Data() }
        #expect(result.cookies.map(\.value) == ["v"])
    }

    @Test func firefoxReaderOnSyntheticDatabase() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "firefox-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try SQLiteFixture.write(to: url, """
            CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
                host TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER, sameSite INTEGER);
            INSERT INTO moz_cookies VALUES(1, '', 'ms', '1', '.mozilla.org', '/', 1704067200000, 1, 1, 2);
            INSERT INTO moz_cookies VALUES(2, '', 's', '2', 'example.com', '/', 1704067200, 0, 0, 0);
            INSERT INTO moz_cookies VALUES(3, '^userContextId=1', 'container', '3', 'example.com', '/', 1704067200, 0, 0, 0);
            """)
        let result = try FirefoxCookieReader.read(databaseAt: url)
        #expect(result.cookies.count == 2)
        let ms = try #require(result.cookies.first { $0.name == "ms" })
        #expect(ms.expires == Date(timeIntervalSince1970: 1_704_067_200))
        #expect(ms.sameSite == .strict && ms.isHTTPOnly && ms.isSecure)
        #expect(result.cookies.first { $0.name == "s" }?.expires == Date(timeIntervalSince1970: 1_704_067_200))
    }

    // MARK: Safari binarycookies

    @Test func safariBinaryCookiesParser() throws {
        let expiry = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let data = BinaryCookiesFixture.make(pages: [
            [
                .init(domain: ".apple.com", name: "a", path: "/", value: "1", flags: 0x5, expiry: expiry),
                .init(domain: "example.com", name: "b", path: "/p", value: "two", flags: 0, expiry: expiry),
            ],
            [.init(domain: ".icloud.com", name: "c", path: "/", value: "3", flags: 0x1, expiry: expiry)],
        ])
        let result = try SafariBinaryCookies.parse(data)
        #expect(result.unreadable == 0)
        #expect(result.cookies.map(\.name) == ["a", "b", "c"])
        let a = result.cookies[0]
        #expect(a.domain == ".apple.com" && a.value == "1" && a.isSecure && a.isHTTPOnly && a.expires == expiry)
        let b = result.cookies[1]
        #expect(b.path == "/p" && b.value == "two" && !b.isSecure && !b.isHTTPOnly)
    }

    @Test func safariParserRejectsGarbage() {
        #expect(throws: CookieImportError.self) { try SafariBinaryCookies.parse(Data("nope".utf8)) }
        #expect(throws: CookieImportError.self) { try SafariBinaryCookies.parse(Data("cook".utf8) + Data([0, 0, 0, 1, 0, 0, 0, 99])) }
    }

    @Test func firefoxProfilesINI() {
        let sections = BrowserDiscovery.parseINI("""
            [General]
            StartWithLastProfile=1

            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/abc.default-release
            """)
        #expect(sections.count == 2)
        #expect(sections[1]["Name"] == "default-release")
        #expect(sections[1]["Path"] == "Profiles/abc.default-release")
    }
}

// MARK: Fixtures

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

enum SQLiteFixture {
    static func write(to url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CookieImportError.database("open") }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw CookieImportError.database(String(cString: sqlite3_errmsg(db)))
        }
    }
}

/// Builds a Safari `Cookies.binarycookies` file in the documented layout.
private enum BinaryCookiesFixture {
    struct Cookie {
        var domain, name, path, value: String
        var flags: UInt32
        var expiry: Date
    }

    static func make(pages: [[Cookie]]) -> Data {
        let pageData = pages.map(page)
        var data = Data("cook".utf8)
        data += be32(UInt32(pages.count))
        for page in pageData { data += be32(UInt32(page.count)) }
        for page in pageData { data += page }
        data += Data(repeating: 0, count: 8) // checksum + footer (ignored)
        return data
    }

    private static func page(_ cookies: [Cookie]) -> Data {
        let records = cookies.map(record)
        let headerSize = 4 + 4 + 4 * cookies.count + 4
        var data = Data([0, 0, 1, 0]) + le32(UInt32(cookies.count))
        var offset = headerSize
        for record in records {
            data += le32(UInt32(offset))
            offset += record.count
        }
        data += le32(0)
        for record in records { data += record }
        return data
    }

    private static func record(_ c: Cookie) -> Data {
        let strings = [c.domain, c.name, c.path, c.value].map { Data($0.utf8) + Data([0]) }
        let fixedSize = 56
        var offsets: [UInt32] = []
        var cursor = fixedSize
        for s in strings {
            offsets.append(UInt32(cursor))
            cursor += s.count
        }
        var data = le32(UInt32(cursor)) + le32(0) + le32(c.flags) + le32(0)
        for o in offsets { data += le32(o) }
        data += Data(repeating: 0, count: 8)
        data += f64(c.expiry.timeIntervalSinceReferenceDate)
        data += f64(c.expiry.timeIntervalSinceReferenceDate - 86_400)
        precondition(data.count == fixedSize)
        for s in strings { data += s }
        return data
    }

    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    private static func f64(_ v: Double) -> Data { withUnsafeBytes(of: v.bitPattern.littleEndian) { Data($0) } }
}
