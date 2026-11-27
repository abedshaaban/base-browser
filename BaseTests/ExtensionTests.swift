import CryptoKit
import Foundation
import Testing
@testable import Base

/// Extensions: Chromium's IDs, the Web Store, CRX packages, the registry and what goes on
/// Chromium's command line.
struct ExtensionTests {
    // MARK: IDs

    @Test func unpackedIDComesFromTheRealPath() {
        // Chromium names an unpacked extension after the SHA-256 of its folder's path, written as
        // `idFromAKeyIsTheHashOfItsBytes` describes.
        #expect(ExtensionID.forPath("/Users/someone/Extensions/example") == "ebmpigjkafgbiobghilgfbpnfnmlkcdl")
    }

    @Test func idFromAKeyIsTheHashOfItsBytes() throws {
        // SHA-256 of the bytes 0…63, first 16 bytes, hex digits 0–f written as a–p.
        let bytes = Data((0 ..< 64).map { UInt8($0) })
        #expect(ExtensionID.forKey(bytes) == "pnokljkmpdhbadgclncgfimnmjkcjoip")
        // A manifest key is base64; PEM markers, spaces and line breaks don't change it.
        let folder = TestSupport.temporaryDirectory()
        let base64 = bytes.base64EncodedString()
        #expect(ExtensionID.forExtension(in: folder, key: base64) == "pnokljkmpdhbadgclncgfimnmjkcjoip")
        let pem = "-----BEGIN PUBLIC KEY-----\n\(base64.prefix(40))\n\(base64.dropFirst(40))\n-----END PUBLIC KEY-----"
        #expect(ExtensionID.forExtension(in: folder, key: pem) == "pnokljkmpdhbadgclncgfimnmjkcjoip")
        #expect(ExtensionID.forExtension(in: folder, key: "not base64!") == nil)
    }

    @Test func webStoreKeyGivesTheWebStoreID() throws {
        // Dark Reader's public key, from its package in the Chrome Web Store.
        let key = try #require(ExtensionID.decodeKey(Self.darkReaderKey))
        #expect(ExtensionID.forKey(key) == "eimadpbcbfnmbkopoojfekhnkhdbieeh")
    }

    @Test func withoutAKeyTheFolderIsFollowedToItsRealPath() throws {
        let folder = TestSupport.temporaryDirectory()
        let link = TestSupport.temporaryDirectory().appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let real = try #require(ExtensionID.realPath(of: folder))
        // The temporary folder is under /var, itself a link to /private/var.
        #expect(real.hasPrefix("/private/"))
        #expect(ExtensionID.forExtension(in: link, key: nil) == ExtensionID.forPath(real))
        #expect(ExtensionID.forExtension(in: folder.appending(path: "missing"), key: nil) == nil)
    }

    // MARK: Web Store

    @Test func webStoreIDsAreFoundInLinksAndOnTheirOwn() {
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
        #expect(ExtensionInstaller.webStoreID(from: id) == id)
        #expect(ExtensionInstaller.webStoreID(from: "  \(id.uppercased())\n") == id)
        #expect(ExtensionInstaller.webStoreID(from: "https://chromewebstore.google.com/detail/dark-reader/\(id)") == id)
        #expect(ExtensionInstaller.webStoreID(from: "https://chromewebstore.google.com/detail/\(id)?hl=en") == id)
        #expect(ExtensionInstaller.webStoreID(from: "https://chrome.google.com/webstore/detail/dark-reader/\(id)/reviews") == id)
        #expect(ExtensionInstaller.webStoreID(from: String(id.dropLast())) == nil)
        #expect(ExtensionInstaller.webStoreID(from: id + "a") == nil)
        #expect(ExtensionInstaller.webStoreID(from: "qimadpbcbfnmbkopoojfekhnkhdbieeh") == nil)
        #expect(ExtensionInstaller.webStoreID(from: "") == nil)
        let url = ExtensionInstaller.webStoreDownloadURL(id: id).absoluteString
        #expect(url.hasPrefix("https://clients2.google.com/") && url.contains("id%3D\(id)"))
    }

    // MARK: CRX packages

    private static func varint(_ value: Int) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        repeat {
            let byte = UInt8(value & 0x7F)
            value >>= 7
            bytes.append(value > 0 ? byte | 0x80 : byte)
        } while value > 0
        return bytes
    }

    private static func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(bytes.count) + bytes
    }

    private static func uint32(_ value: Int) -> [UInt8] {
        (0 ..< 4).map { UInt8((value >> ($0 * 8)) & 0xFF) }
    }

    private static let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04, 1, 2, 3]

    /// A CRX3 package as the Web Store makes them: its own key first, then the extension's, then
    /// the signed ID (which belongs to the extension's key).
    private static func crx3(keys: [[UInt8]], signedFor signer: [UInt8]?) -> Data {
        var header: [UInt8] = []
        for key in keys { header += field(2, field(1, key) + field(2, [9, 9, 9])) }
        if let signer { header += field(10000, field(1, SHA256Prefix.of(Data(signer)))) }
        return Data(Array("Cr24".utf8) + uint32(3) + uint32(header.count) + header + zip)
    }

    @Test func crx3KeyIsTheOneTheIDWasSignedFor() throws {
        let store = Array(repeating: UInt8(1), count: 40)
        let own = Array(repeating: UInt8(2), count: 50)
        let package = Self.crx3(keys: [store, own], signedFor: own)
        #expect(try ExtensionInstaller.crxPublicKey(of: package) == Data(own))
        #expect(try ExtensionInstaller.zipPayload(of: package) == Data(Self.zip))
        // Chromium refuses a package that doesn't say which key it was signed for, or names another.
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.crxPublicKey(of: Self.crx3(keys: [store, own], signedFor: nil)) }
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.crxPublicKey(of: Self.crx3(keys: [store], signedFor: own)) }
    }

    @Test func crx2KeyAndPlainZips() throws {
        let key: [UInt8] = [7, 7, 7, 7]
        let crx2 = Data(Array("Cr24".utf8) + Self.uint32(2) + Self.uint32(key.count) + Self.uint32(2) + key + [0, 0] + Self.zip)
        #expect(try ExtensionInstaller.crxPublicKey(of: crx2) == Data(key))
        #expect(try ExtensionInstaller.zipPayload(of: crx2) == Data(Self.zip))
        #expect(try ExtensionInstaller.crxPublicKey(of: Data(Self.zip)) == nil)
    }

    @Test func damagedCRXHeadersAreRefused() {
        let truncated = Data(Array("Cr24".utf8) + Self.uint32(3) + Self.uint32(500) + [1, 2, 3])
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.crxPublicKey(of: truncated) }
        let garbage = Data(Array("Cr24".utf8) + Self.uint32(3) + Self.uint32(3) + [0xFF, 0xFF, 0xFF])
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.crxPublicKey(of: garbage) }
        let unknownVersion = Data(Array("Cr24".utf8) + Self.uint32(9) + Self.uint32(0))
        #expect(throws: ExtensionInstaller.Failure.self) { try ExtensionInstaller.crxPublicKey(of: unknownVersion) }
    }

    // MARK: Writing the key

    private func manifestFolder(_ text: String) throws -> URL {
        let folder = TestSupport.temporaryDirectory()
        try Data(text.utf8).write(to: folder.appending(path: "manifest.json"))
        return folder
    }

    private func manifestJSON(in folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func packageKeyIsAddedToTheManifest() throws {
        let key = Data((0 ..< 64).map { UInt8($0) })
        let folder = try manifestFolder("{\n  \"name\": \"Example\",\n  \"manifest_version\": 3\n}\n")
        try ExtensionInstaller.addKey(key, toManifestIn: folder)
        let json = try manifestJSON(in: folder)
        #expect(json["key"] as? String == key.base64EncodedString())
        #expect(json["name"] as? String == "Example")
        let manifest = try ExtensionManifest(folder: folder)
        #expect(ExtensionID.forExtension(in: folder, key: manifest.key) == "pnokljkmpdhbadgclncgfimnmjkcjoip")
    }

    @Test func aKeyAlreadyInTheManifestStays() throws {
        let folder = try manifestFolder("{\"key\": \"AAAA\", \"name\": \"Example\"}")
        try ExtensionInstaller.addKey(Data([1, 2, 3]), toManifestIn: folder)
        #expect(try manifestJSON(in: folder)["key"] as? String == "AAAA")
    }

    @Test func aKeyGoesIntoAnEmptyManifestToo() throws {
        let folder = try manifestFolder("\u{FEFF}{ }")
        try ExtensionInstaller.addKey(Data([1, 2, 3]), toManifestIn: folder)
        #expect(try ExtensionManifest(folder: folder).key == Data([1, 2, 3]).base64EncodedString())
    }

    // MARK: Manifest

    @Test func manifestNamesAreLocalizedAndTheButtonIsRead() throws {
        let folder = try manifestFolder("""
            {
              "name": "__MSG_extName__", "version": "1.2", "manifest_version": 3, "default_locale": "en",
              "description": "Made by __MSG_author__.",
              "permissions": ["storage", "tabs", "https://example.com/*"],
              "host_permissions": ["<all_urls>"],
              "content_scripts": [{"matches": ["https://*.test/*"], "js": ["a.js"]}],
              "icons": {"16": "i16.png", "48": "i48.png", "128": "i128.png"},
              "action": {"default_popup": "popup.html", "default_icon": "/icons/action.png"},
              "options_page": "old.html", "options_ui": {"page": "options.html"},
            }
            """)
        let locale = folder.appending(path: "_locales/en", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locale, withIntermediateDirectories: true)
        try Data(#"{"extname": {"message": "Example"}, "Author": {"message": "someone"}}"#.utf8).write(to: locale.appending(path: "messages.json"))
        let manifest = try ExtensionManifest(folder: folder)
        #expect(manifest.name == "Example")
        #expect(manifest.description == "Made by someone.")
        #expect(manifest.permissions == ["storage", "tabs"])
        #expect(manifest.siteAccess == ["<all_urls>", "https://*.test/*", "https://example.com/*"])
        #expect(manifest.action?.popup == "popup.html")
        #expect(manifest.action?.title == nil)
        #expect(manifest.optionsPage == "options.html")
        #expect(manifest.toolbarIconPath == "/icons/action.png")
        #expect(ExtensionManifest.bestIcon(in: manifest.icons, forPixels: 32) == "i48.png")
        #expect(ExtensionManifest.bestIcon(in: manifest.icons, forPixels: 256) == "i128.png")
    }

    @Test func manifestV2ButtonsAndMissingOnes() {
        let browserAction = ExtensionManifest(json: ["name": "A", "browser_action": ["default_title": "Do it"]])
        #expect(browserAction.action?.title == "Do it")
        #expect(browserAction.action?.popup == nil)
        #expect(ExtensionManifest(json: ["name": "B", "page_action": [String: Any]()]).action != nil)
        #expect(ExtensionManifest(json: ["name": "C"]).action == nil)
    }

    @Test func manifestPathsCantLeaveTheExtension() {
        let folder = URL(fileURLWithPath: "/tmp/ext", isDirectory: true)
        #expect(ExtensionManifest.fileInside(folder, path: "/icons/a.png")?.path == "/tmp/ext/icons/a.png")
        #expect(ExtensionManifest.fileInside(folder, path: "../../etc/passwd") == nil)
        #expect(ExtensionManifest.fileInside(folder, path: "icons/../../secret") == nil)
        #expect(ExtensionManifest.fileInside(folder, path: "") == nil)
    }

    @Test func pagesAreAddressedInsideTheirExtension() {
        let id = "ebmpigjkafgbiobghilgfbpnfnmlkcdl"
        func address(_ path: String) -> String? { ExtensionHost.address(of: path, inExtension: id)?.absoluteString }
        #expect(address("popup.html") == "chrome-extension://\(id)/popup.html")
        // A manifest may start the path with "/"; it is still the extension's own file.
        #expect(address("/ui/options.html?tab=1") == "chrome-extension://\(id)/ui/options.html?tab=1")
        #expect(address("pages/my page.html") == "chrome-extension://\(id)/pages/my%20page.html")
        // Nothing reaches outside it.
        #expect(address("//evil.test/x.html") == "chrome-extension://\(id)/evil.test/x.html")
        #expect(address("https://evil.test/") == nil)
    }

    // MARK: Registry

    @Test func registryFromTheWebKitVersionStillLoads() throws {
        // Written by Base when extensions ran on WebKit. Same file, same place: they must come back.
        let file = TestSupport.temporaryDirectory().appending(path: "registry.json")
        try Data("""
            [{"id":"6F1C2B9E-6C0A-4D84-9C51-0D3C2B7A9E11","name":"Dark Reader","version":"4.9.110",\
            "source":"webstore:eimadpbcbfnmbkopoojfekhnkhdbieeh","enabled":true,"grantedPermissions":["storage","tabs"],\
            "grantedMatchPatterns":["<all_urls>"],"installedAt":786123456.789},
            {"id":"0B5D3A61-2F7E-4C1B-8A2D-5E6F7A8B9C0D","name":"Local","version":"1.0","source":"/Users/me/ext",\
            "enabled":false,"grantedPermissions":[],"grantedMatchPatterns":[],"installedAt":786000000}]
            """.utf8).write(to: file)
        let records = ExtensionHost.readRegistry(from: file)
        #expect(records.count == 2)
        let first = try #require(records.first)
        #expect(first.id == UUID(uuidString: "6F1C2B9E-6C0A-4D84-9C51-0D3C2B7A9E11"))
        #expect(first.name == "Dark Reader" && first.enabled && first.source == "webstore:eimadpbcbfnmbkopoojfekhnkhdbieeh")
        #expect(first.grantedMatchPatterns == ["<all_urls>"])
        #expect(first.installedAt == Date(timeIntervalSinceReferenceDate: 786123456.789))
        #expect(records.last?.enabled == false)
        // And what this version writes reads back the same way.
        let rewritten = try JSONDecoder().decode([InstalledExtension].self, from: JSONEncoder().encode(records))
        #expect(rewritten == records)
    }

    // MARK: What Chromium is asked to load

    private func record(_ id: UUID = UUID(), enabled: Bool = true) -> InstalledExtension {
        InstalledExtension(
            id: id, name: "Example", version: "1", source: "test", enabled: enabled,
            grantedPermissions: [], grantedMatchPatterns: [], installedAt: .now
        )
    }

    @Test func onlyEnabledFoldersInsideTheExtensionsFolderLoad() throws {
        let fm = FileManager.default
        let directory = TestSupport.temporaryDirectory().appending(path: "Extensions", directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let (enabled, disabled, missing, file, linked) = (record(), record(enabled: false), record(), record(), record())
        for item in [enabled, disabled] {
            try fm.createDirectory(at: directory.appending(path: item.id.uuidString), withIntermediateDirectories: true)
        }
        try Data().write(to: directory.appending(path: file.id.uuidString))
        // A link out of the Extensions folder would load whatever it points to.
        let outside = TestSupport.temporaryDirectory()
        try fm.createSymbolicLink(at: directory.appending(path: linked.id.uuidString), withDestinationURL: outside)

        let list = ExtensionHost.loadList(for: [enabled, disabled, missing, file, linked, enabled], in: directory)
        let expected = try #require(ExtensionID.realPath(of: directory.appending(path: enabled.id.uuidString)))
        #expect(list == [expected])
        #expect(ExtensionHost.loadList(for: [], in: directory).isEmpty)
    }

    @Test func pathsWithCommasAreLeftOut() throws {
        // Chromium splits its list at commas: this one would turn into two other paths.
        let directory = TestSupport.temporaryDirectory().appending(path: "Base, Extensions", directoryHint: .isDirectory)
        let item = record()
        try FileManager.default.createDirectory(at: directory.appending(path: item.id.uuidString), withIntermediateDirectories: true)
        #expect(ExtensionHost.loadList(for: [item], in: directory).isEmpty)
    }

    // swiftlint:disable:next line_length
    private static let darkReaderKey = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAqBY2tfTtJYiVMirbII2r3WofqCDaxS2zwPddSsgxUWKRm/MW/ymL2ZaP24MmwnegGIoxHkBVyi4cps4/q76c98ViyijoQvdJjAv3ZtUOwbWlYnZ5pU6gPCeZrScHxoTJdxxJJ30DZpMc6qsc3yJVQJlABG2FQFPrhPEGFLP9sCq/M7pY1xH++KsG+jYLB6cU3ItvZ4zntUXRwG2ZBx+XZelsd6FdkVXbDXj/47TNk2Qq8PAqyiK45GgQ+KJjuISAo89ip1xI4tONLCjSHPinD3nz6HiMikQzwn4L8SsB4Wy7rBhMhPRGIWbwHed+L+W3LXhB05Lhwk0YxuOb7QNWRQIDAQAB"
}
