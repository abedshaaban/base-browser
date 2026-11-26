import Foundation

/// Persistent registry entry for an installed extension. Files live in `Extensions/<id>/`.
struct InstalledExtension: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var version: String
    /// Human-readable origin: a folder path, archive file name, or `webstore:<id>`.
    var source: String
    var enabled: Bool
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

    static func webStoreDownloadURL(id: String) -> URL {
        // `id` is validated as 32 lowercase letters by `webStoreID(from:)`, so this always parses.
        // swiftlint:disable:next force_unwrapping
        URL(string: "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=141.0&acceptformat=crx2,crx3&x=id%3D\(id)%26uc")!
    }

    /// Populates `destination` (which must not exist) with the unpacked extension, manifest.json at its root.
    @concurrent
    static func stage(_ source: ExtensionSource, into destination: URL) async throws {
        let fm = FileManager.default
        switch source {
        case .folder(let folder):
            try fm.copyItem(at: folder, to: destination)
        case .archive(let file):
            try unpack(try Data(contentsOf: file), into: destination)
            try validate(destination)
        case .webStore(let id):
            var request = URLRequest(url: webStoreDownloadURL(id: id))
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw Failure.download("HTTP \(http.statusCode)")
            }
            guard !data.isEmpty else { throw Failure.download("The Web Store returned no package (the extension may not exist).") }
            guard data.count <= maxPackageBytes else { throw Failure.unsafeContents("the package is unreasonably large.") }
            try unpack(data, into: destination)
            try validate(destination)
        }
        try hoistManifest(in: destination)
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

    /// Strips a CRX2/CRX3 header if present, then unzips.
    private static func unpack(_ data: Data, into destination: URL) throws {
        let zip = try zipPayload(of: data)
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
    }

    static func zipPayload(of data: Data) throws -> Data {
        let bytes = [UInt8](data.prefix(16))
        func uint32(at offset: Int) -> Int {
            guard bytes.count >= offset + 4 else { return 0 }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return data }
        guard bytes.starts(with: Array("Cr24".utf8)) else { throw Failure.notAnArchive }

        let start: Int
        switch uint32(at: 4) {
        case 3: start = 12 + uint32(at: 8)
        case 2: start = 16 + uint32(at: 8) + uint32(at: 12)
        default: throw Failure.invalidCRX
        }
        guard start < data.count else { throw Failure.invalidCRX }
        return data.subdata(in: data.startIndex + start ..< data.endIndex)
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
