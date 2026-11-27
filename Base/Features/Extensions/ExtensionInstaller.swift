import CryptoKit
import Foundation

/// Persistent registry entry for an installed extension. Files live in `Extensions/<id>/`.
/// The format is the one Base has always written, so extensions installed by earlier versions stay.
struct InstalledExtension: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var version: String
    /// Human-readable origin: a folder path, archive file name, or `webstore:<id>`.
    var source: String
    var enabled: Bool
    /// What it asked for when it was installed, as shown in the question before installing.
    var grantedPermissions: [String]
    var grantedMatchPatterns: [String]
    var installedAt: Date
}

nonisolated enum ExtensionSource: Sendable {
    case folder(URL)
    case archive(URL)
    case webStore(id: String)
}

/// File work for installing extensions: copying folders, unpacking .zip / .crx, and Chrome Web Store downloads.
nonisolated enum ExtensionInstaller {
    enum Failure: LocalizedError {
        case invalidCRX
        case notAnArchive
        case missingManifest
        case invalidWebStoreInput
        case download(String)
        case unzip(String)
        case unsafeContents(String)

        var errorDescription: String? {
            switch self {
            case .invalidCRX: "The file is not a valid CRX package."
            case .notAnArchive: "The file is neither a .zip nor a .crx package."
            case .missingManifest: "No manifest.json was found in the extension."
            case .invalidWebStoreInput: "Enter a Chrome Web Store URL or a 32-character extension ID."
            case .download(let reason): "Download failed: \(reason)"
            case .unzip(let reason): "Could not unpack the extension: \(reason)"
            case .unsafeContents(let reason): "The extension can't be installed: \(reason)"
            }
        }
    }

    static var directory: URL {
        let dir = AppPaths.supportDirectory.appending(path: "Extensions", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var registryURL: URL { directory.appending(path: "registry.json") }

    static func folder(for id: UUID) -> URL {
        directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Extracts a Chrome extension ID from a Web Store URL or a bare ID.
    static func webStoreID(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = text.firstMatch(of: /(?:^|[^a-p])([a-p]{32})(?:$|[^a-p])/) else { return nil }
        return String(match.1)
    }

    /// The Web Store hands out the package built for the Chromium version that asks.
    static var chromiumMajorVersion: String {
        String(ChromiumRuntime.chromiumVersion.split(separator: ".").first ?? "158")
    }

    static func webStoreDownloadURL(id: String) -> URL {
        // `id` is validated as 32 lowercase letters by `webStoreID(from:)`, so this always parses.
        // swiftlint:disable:next force_unwrapping
        URL(string: "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(chromiumMajorVersion).0&acceptformat=crx3&x=id%3D\(id)%26uc")!
    }

    /// Populates `destination` (which must not exist) with the unpacked extension, manifest.json at its root.
    @concurrent
    static func stage(_ source: ExtensionSource, into destination: URL) async throws {
        let fm = FileManager.default
        var key: Data?
        switch source {
        case .folder(let folder):
            try fm.copyItem(at: folder, to: destination)
        case .archive(let file):
            // Read whole: refused first if it is bigger than any downloaded package may be.
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= maxPackageBytes else { throw Failure.unsafeContents("the package is unreasonably large.") }
            key = try unpack(try Data(contentsOf: file), into: destination)
            try validate(destination)
        case .webStore(let id):
            var request = URLRequest(url: webStoreDownloadURL(id: id))
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromiumMajorVersion).0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw Failure.download("HTTP \(http.statusCode)")
            }
            guard !data.isEmpty else { throw Failure.download("The Web Store returned no package (the extension may not exist).") }
            guard data.count <= maxPackageBytes else { throw Failure.unsafeContents("the package is unreasonably large.") }
            key = try unpack(data, into: destination)
            try validate(destination)
        }
        try hoistManifest(in: destination)
        // The package's own key goes into the manifest, so Chromium gives the extension the ID it has
        // in the Web Store (some extensions' servers expect it) rather than one made from its folder.
        if let key { try addKey(key, toManifestIn: destination) }
    }

    static let maxPackageBytes = 200 * 1024 * 1024
    static let maxUnpackedBytes = 500 * 1024 * 1024

    /// An extension's files are served to its pages. A link inside a downloaded package could point
    /// anywhere on the Mac and expose whatever it points to, so packages containing links are
    /// refused, as are ones that unpack to an absurd size. (A folder the user picked is theirs to judge.)
    static func validate(_ root: URL) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else { return }
        var total = 0
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                throw Failure.unsafeContents("it contains a link to another location (\(file.lastPathComponent)).")
            }
            total += values.fileSize ?? 0
            if total > maxUnpackedBytes { throw Failure.unsafeContents("it is unreasonably large once unpacked.") }
        }
    }

    /// Strips a CRX2/CRX3 header if present, then unzips. Returns the package's public key (CRX only).
    private static func unpack(_ data: Data, into destination: URL) throws -> Data? {
        let zip = try zipPayload(of: data)
        let key = try crxPublicKey(of: data)
        let temp = FileManager.default.temporaryDirectory.appending(path: "base-ext-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: temp) }
        try zip.write(to: temp)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", temp.path, destination.path]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw Failure.unzip(message.isEmpty ? "ditto exited with \(process.terminationStatus)" : message)
        }
        return key
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> Int {
        guard bytes.count >= offset + 4 else { return 0 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }

    static func zipPayload(of data: Data) throws -> Data {
        let bytes = [UInt8](data.prefix(16))
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return data }
        guard bytes.starts(with: Array("Cr24".utf8)) else { throw Failure.notAnArchive }

        let start: Int
        switch uint32(bytes, at: 4) {
        case 3: start = 12 + uint32(bytes, at: 8)
        case 2: start = 16 + uint32(bytes, at: 8) + uint32(bytes, at: 12)
        default: throw Failure.invalidCRX
        }
        guard start < data.count else { throw Failure.invalidCRX }
        return data.subdata(in: data.startIndex + start ..< data.endIndex)
    }

    // MARK: Keys

    /// The public key (DER) that signs a CRX package, from which Chromium makes the extension's ID.
    /// Nil for a plain .zip. A CRX3 header can carry several keys (the Web Store's own comes first);
    /// the extension's is the one whose hash matches the ID the header was signed for.
    static func crxPublicKey(of data: Data) throws -> Data? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: Array("Cr24".utf8)) else { return nil }
        switch uint32(bytes, at: 4) {
        case 2:
            let length = uint32(bytes, at: 8)
            guard length > 0, bytes.count >= 16 + length else { throw Failure.invalidCRX }
            return Data(bytes[16 ..< 16 + length])
        case 3:
            let length = uint32(bytes, at: 8)
            guard bytes.count >= 12 + length else { throw Failure.invalidCRX }
            return try crx3Key(header: Array(bytes[12 ..< 12 + length]))
        default:
            throw Failure.invalidCRX
        }
    }

    /// Reads a `CrxFileHeader` (protocol buffers): keys from `sha256_with_rsa` (2) and
    /// `sha256_with_ecdsa` (3), each an `AsymmetricKeyProof` whose `public_key` is field 1, and the
    /// ID the package was signed for in `signed_header_data` (10000), a `SignedData` with `crx_id` (1).
    private static func crx3Key(header: [UInt8]) throws -> Data {
        guard let fields = ProtobufReader.fields(of: header) else { throw Failure.invalidCRX }
        var keys: [Data] = []
        var crxID: Data?
        for (number, value) in fields {
            switch number {
            case 2, 3:
                guard let proof = ProtobufReader.fields(of: value) else { throw Failure.invalidCRX }
                keys += proof.filter { $0.number == 1 }.map { Data($0.value) }
            case 10000:
                crxID = ProtobufReader.fields(of: value)?.first { $0.number == 1 }.map { Data($0.value) }
            default:
                break
            }
        }
        // Chromium refuses a package without that ID, or none of whose keys it belongs to.
        guard let crxID, let key = keys.first(where: { Data(SHA256Prefix.of($0)) == crxID }) else { throw Failure.invalidCRX }
        return key
    }

    /// Writes `"key"` into the extension's manifest, unless it has one already. Only that line is
    /// added; the rest of the file stays as it was.
    static func addKey(_ key: Data, toManifestIn folder: URL) throws {
        let file = folder.appending(path: "manifest.json")
        let data = try Data(contentsOf: file)
        guard let manifest = ExtensionManifest.object(from: data) else { throw Failure.missingManifest }
        if manifest["key"] != nil { return }
        var text = String(decoding: data, as: UTF8.self)
        guard let brace = text.firstIndex(of: "{") else { throw Failure.missingManifest }
        let rest = text[text.index(after: brace)...].drop { $0.isWhitespace || $0.isNewline }
        // An empty object takes no comma after the new entry.
        let entry = "\n  \"key\": \"\(key.base64EncodedString())\"" + (rest.first == "}" ? "\n" : ",")
        text.insert(contentsOf: entry, at: text.index(after: brace))
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// Archives often wrap the extension in a single top-level folder; move its contents up.
    private static func hoistManifest(in root: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.appending(path: "manifest.json").path) { return }
        let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.lastPathComponent != "__MACOSX" && !$0.lastPathComponent.hasPrefix(".") }
        guard children.count == 1, let inner = children.first,
              fm.fileExists(atPath: inner.appending(path: "manifest.json").path) else { throw Failure.missingManifest }
        for item in try fm.contentsOfDirectory(at: inner, includingPropertiesForKeys: nil) {
            try fm.moveItem(at: item, to: root.appending(path: item.lastPathComponent))
        }
        try fm.removeItem(at: inner)
    }
}

/// The first 16 bytes of a SHA-256 hash: what a CRX3 header calls the package's ID.
nonisolated enum SHA256Prefix {
    static func of(_ data: Data) -> [UInt8] {
        Array(SHA256.hash(data: data).prefix(16))
    }
}

/// Just enough of the protocol buffers wire format to read a CRX3 header: every field is kept as
/// raw bytes (length-delimited ones without their length), and nothing is checked against a schema.
nonisolated enum ProtobufReader {
    /// The fields of a message in order, or nil when the bytes aren't a valid message.
    static func fields(of bytes: [UInt8]) -> [(number: Int, value: [UInt8])]? {
        var fields: [(number: Int, value: [UInt8])] = []
        var index = 0
        while index < bytes.count {
            guard let tag = varint(bytes, &index) else { return nil }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard varint(bytes, &index) != nil else { return nil }
                fields.append((number, []))
            case 1, 5:
                let size = tag & 7 == 1 ? 8 : 4
                guard index + size <= bytes.count else { return nil }
                fields.append((number, Array(bytes[index ..< index + size])))
                index += size
            case 2:
                guard let length = varint(bytes, &index), length <= UInt64(bytes.count - index) else { return nil }
                let end = index + Int(length)
                fields.append((number, Array(bytes[index ..< end])))
                index = end
            default:
                return nil
            }
        }
        return fields
    }

    private static func varint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }
}
