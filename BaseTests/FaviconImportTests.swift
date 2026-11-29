import AppKit
import Foundation
import Testing
@testable import Base

/// Bringing other browsers' icons over with an import, so imported tabs show them before loading.
struct FaviconImportTests {
    private let directory = TestSupport.temporaryDirectory()

    @Test func chromiumIconsForPagesAndTheirSites() throws {
        let url = directory.appending(path: "Favicons")
        // Icon 1 (two sizes) is the spreadsheets', 2 the documents', 3 a touch icon; other.test isn't asked for.
        try SQLiteFixture.write(to: url, """
            CREATE TABLE icon_mapping (id INTEGER PRIMARY KEY, page_url TEXT NOT NULL, icon_id INTEGER, page_url_type INTEGER DEFAULT 0);
            CREATE TABLE favicons (id INTEGER PRIMARY KEY, url TEXT NOT NULL, icon_type INTEGER DEFAULT 1);
            CREATE TABLE favicon_bitmaps (id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0,
                image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0);
            INSERT INTO favicons VALUES (1, 'https://docs.test/sheet.ico', 1), (2, 'https://docs.test/doc.ico', 1), (3, 'https://docs.test/touch.png', 2);
            INSERT INTO favicon_bitmaps (icon_id, image_data, width) VALUES
                (1, X'0116', 16), (1, X'0132', 32), (2, X'0232', 32), (3, X'03B4', 180);
            INSERT INTO icon_mapping (page_url, icon_id) VALUES
                ('https://docs.test/sheet/1', 1), ('https://docs.test/sheet/2', 1), ('https://docs.test/doc', 3),
                ('https://docs.test/doc', 2), ('https://other.test/', 2);
            """)
        let pages = [try TestSupport.url("https://docs.test/doc"), try TestSupport.url("https://docs.test/sheet/1")]
        let icons = try FaviconReader.readChromium(databaseAt: url, pages: pages)

        // Each page its own icon, not the touch icon, at 32 pixels rather than 16.
        #expect(icons.pages == ["https://docs.test/doc": Data([0x02, 0x32]), "https://docs.test/sheet/1": Data([0x01, 0x32])])
        // The site: the icon most of its pages use.
        #expect(icons.sites == ["https://docs.test": Data([0x01, 0x32])])
    }

    @Test func firefoxIconsAndASitesOwnIcon() throws {
        let url = directory.appending(path: "favicons.sqlite")
        try SQLiteFixture.write(to: url, """
            CREATE TABLE moz_icons (id INTEGER PRIMARY KEY, icon_url TEXT NOT NULL, width INTEGER NOT NULL DEFAULT 0,
                root INTEGER NOT NULL DEFAULT 0, data BLOB);
            CREATE TABLE moz_pages_w_icons (id INTEGER PRIMARY KEY, page_url TEXT NOT NULL);
            CREATE TABLE moz_icons_to_pages (page_id INTEGER NOT NULL, icon_id INTEGER NOT NULL);
            INSERT INTO moz_icons VALUES (1, 'https://fox.test/icon.png', 16, 0, X'0116'), (2, 'https://fox.test/icon.png', 64, 0, X'0164'),
                (3, 'https://root.test/favicon.ico', 32, 1, X'0332'), (4, 'https://root.test/favicon.ico', 16, 1, X'0316');
            INSERT INTO moz_pages_w_icons VALUES (1, 'https://fox.test/a');
            INSERT INTO moz_icons_to_pages VALUES (1, 1), (1, 2);
            """)
        let pages = [try TestSupport.url("https://fox.test/a"), try TestSupport.url("https://root.test/b")]
        let icons = try FaviconReader.readFirefox(databaseAt: url, pages: pages)

        // An icon's sizes are rows of one address: the nearest bigger than 32 beats 16.
        #expect(icons.pages == ["https://fox.test/a": Data([0x01, 0x64])])
        #expect(icons.sites == ["https://fox.test": Data([0x01, 0x64]), "https://root.test": Data([0x03, 0x32])])
    }

    @Test func nothingAskedForReadsNothing() throws {
        let url = directory.appending(path: "Favicons")
        try SQLiteFixture.write(to: url, """
            CREATE TABLE icon_mapping (id INTEGER PRIMARY KEY, page_url TEXT NOT NULL, icon_id INTEGER);
            CREATE TABLE favicons (id INTEGER PRIMARY KEY, url TEXT NOT NULL, icon_type INTEGER DEFAULT 1);
            CREATE TABLE favicon_bitmaps (id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, image_data BLOB, width INTEGER DEFAULT 0);
            INSERT INTO favicons VALUES (1, 'https://a.test/i.ico', 1);
            INSERT INTO favicon_bitmaps (icon_id, image_data, width) VALUES (1, X'01', 16);
            INSERT INTO icon_mapping (page_url, icon_id) VALUES ('https://a.test/', 1);
            """)
        #expect(try FaviconReader.readChromium(databaseAt: url, pages: [try TestSupport.url("https://b.test/")]).isEmpty)
    }

    @Test func importedIconsAreKeptButDontReplaceKnownOnes() throws {
        let loader = FaviconLoader(directory: directory.appending(path: "Icons", directoryHint: .isDirectory))
        let page = try TestSupport.url("https://site.test/page")
        let site = try #require(FaviconLoader.key(for: page))
        #expect(loader.cached(for: page) == nil)

        loader.addImported(Self.png(red: 1), forSite: site)
        let first = try #require(loader.cached(for: page))
        loader.addImported(Self.png(red: 0), forSite: site)
        #expect(loader.cached(for: page) === first)
        // Not an image: nothing is kept.
        loader.addImported(Data("not an image".utf8), forSite: "https://other.test")
        #expect(loader.cached(for: try TestSupport.url("https://other.test/")) == nil)
    }

    private static func png(red: CGFloat) -> Data {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor(red: red, green: 0.2, blue: 0.4, alpha: 1).setFill()
            rect.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }
}
