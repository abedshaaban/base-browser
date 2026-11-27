import AppKit
import CryptoKit
import Foundation

/// What Base reads from an extension's manifest.json: enough to list it, to ask before installing
/// it and to give it a toolbar button. Chromium reads the manifest again itself to run it.
nonisolated struct ExtensionManifest: Sendable {
    struct Action: Sendable {
        /// The button's tooltip (`default_title`).
        let title: String?
        /// Extension-relative path of the pop-up page (`default_popup`).
        let popup: String?
        /// Icon files by size in pixels (`default_icon`).
        let icons: [Int: String]
    }

    let name: String
    let version: String
    let description: String
    let manifestVersion: Int
    /// The extension's public key (`key`, base64 DER), which fixes its ID wherever it is installed.
    let key: String?
    /// The toolbar button (`action`, or `browser_action` / `page_action` in Manifest V2).
    let action: Action?
    /// Extension-relative path of the options page (`options_ui.page` or `options_page`).
    let optionsPage: String?
    let icons: [Int: String]
    /// API permissions, such as "storage" or "tabs".
    let permissions: [String]
    /// The sites it can read and change: host permissions and where its content scripts run.
    let siteAccess: [String]

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "The extension’s manifest.json can’t be read." }
    }

    /// Reads `manifest.json` in `folder`, with `__MSG_…__` names put in the user's language.
    init(folder: URL) throws {
        let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
        guard let json = Self.object(from: data) else { throw Failure.unreadable }
        let locale = json["default_locale"] as? String
        self.init(json: json, messages: Self.messages(in: folder, defaultLocale: locale))
    }

    init(json: [String: Any], messages: [String: String] = [:]) {
        func text(_ value: Any?) -> String? {
            (value as? String).map { Self.localized($0, messages: messages) }
        }
        name = text(json["name"]) ?? "Untitled Extension"
        version = (json["version_name"] as? String) ?? (json["version"] as? String) ?? ""
        description = text(json["description"]) ?? ""
        manifestVersion = (json["manifest_version"] as? Int) ?? 2
        key = json["key"] as? String
        let actionJSON = (json["action"] ?? json["browser_action"] ?? json["page_action"]) as? [String: Any]
        action = actionJSON.map { action in
            Action(
                title: text(action["default_title"]).flatMap { $0.isEmpty ? nil : $0 },
                popup: (action["default_popup"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                icons: Self.icons(from: action["default_icon"])
            )
        }
        let optionsUI = (json["options_ui"] as? [String: Any])?["page"] as? String
        optionsPage = [optionsUI, json["options_page"] as? String].compactMap { $0 }.first { !$0.isEmpty }
        icons = Self.icons(from: json["icons"])

        let requested = (json["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        permissions = Array(Set(requested.filter { !Self.isSitePattern($0) })).sorted()
        var sites = requested.filter(Self.isSitePattern)
        sites += (json["host_permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        for script in json["content_scripts"] as? [[String: Any]] ?? [] {
            sites += (script["matches"] as? [Any] ?? []).compactMap { $0 as? String }
        }
        siteAccess = Array(Set(sites)).sorted()
    }

    /// The manifest as a JSON object. Chromium accepts a few things strict JSON doesn't (a byte
    /// order mark, comments, trailing commas), so this does too.
    static func object(from data: Data) -> [String: Any]? {
        var data = data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        if let strict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return strict }
        return (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any]
    }

    private static func isSitePattern(_ permission: String) -> Bool {
        permission == "<all_urls>" || permission.contains("://")
    }

    /// `"icon.png"` or `{"16": "icon16.png", "32": "icon32.png"}`.
    private static func icons(from value: Any?) -> [Int: String] {
        if let path = value as? String { return [0: path] }
        guard let sizes = value as? [String: Any] else { return [:] }
        var icons: [Int: String] = [:]
        for (size, path) in sizes {
            if let size = Int(size), let path = path as? String { icons[size] = path }
        }
        return icons
    }

    // MARK: Icons

    /// The toolbar icon: the button's own, else the extension's.
    var toolbarIconPath: String? {
        Self.bestIcon(in: action?.icons ?? [:], forPixels: 32) ?? Self.bestIcon(in: icons, forPixels: 32)
    }

    /// The smallest icon at least `pixels` wide, else the biggest there is.
    static func bestIcon(in icons: [Int: String], forPixels pixels: Int) -> String? {
        let sizes = icons.keys.sorted()
        guard let size = sizes.first(where: { $0 >= pixels }) ?? sizes.last else { return nil }
        return icons[size]
    }

    /// An image from inside the extension's folder. Nil for paths that lead out of it.
    static func image(at path: String, in folder: URL) -> NSImage? {
        guard let file = fileInside(folder, path: path) else { return nil }
        return NSImage(contentsOf: file)
    }

    /// Security: a manifest names files relative to the extension; "../" can't reach past it.
    static func fileInside(_ folder: URL, path: String) -> URL? {
        let relative = path.drop { $0 == "/" }
        guard !relative.isEmpty else { return nil }
        let root = folder.standardizedFileURL.path
        let file = folder.appending(path: String(relative)).standardizedFileURL
        return file.path.hasPrefix(root + "/") ? file : nil
    }

    // MARK: Localization

    /// Puts `__MSG_name__` placeholders in the user's language, as Chrome does.
    static func localized(_ text: String, messages: [String: String]) -> String {
        guard text.contains("__MSG_") else { return text }
        return text.replacing(/__MSG_([A-Za-z0-9_@]+)__/) { match in
            messages[String(match.1).lowercased()] ?? ""
        }
    }

    /// The messages of the best language the extension has: the user's first, then its own default.
    /// Keys are lowercased (Chrome matches them without regard to case).
    static func messages(in folder: URL, defaultLocale: String?) -> [String: String] {
        var candidates: [String] = []
        for language in Locale.preferredLanguages {
            let code = language.replacing("-", with: "_")
            candidates.append(code)
            if let base = code.split(separator: "_").first { candidates.append(String(base)) }
        }
        if let defaultLocale { candidates.append(defaultLocale) }
        for locale in candidates {
            let file = folder.appending(path: "_locales/\(locale)/messages.json")
            guard let data = try? Data(contentsOf: file), let json = object(from: data) else { continue }
            var messages: [String: String] = [:]
            for (key, value) in json {
                if let message = (value as? [String: Any])?["message"] as? String { messages[key.lowercased()] = message }
            }
            return messages
        }
        return [:]
    }
}

/// Chromium's name for an extension: 32 letters a–p, taken from a SHA-256 hash. Its `chrome-extension://`
/// address and its storage go by this name.
nonisolated enum ExtensionID {
    /// An installed extension's ID: from its public key when the manifest has one (the same ID
    /// as in the Chrome Web Store), otherwise from the real path of its folder, as Chromium does for
    /// extensions it loads unpacked. Nil when the folder isn't there or the key can't be read.
    static func forExtension(in folder: URL, key: String?) -> String? {
        if let key {
            guard let der = decodeKey(key) else { return nil }
            return forKey(der)
        }
        guard let path = realPath(of: folder) else { return nil }
        return forPath(path)
    }

    static func forKey(_ der: Data) -> String {
        fromHash(SHA256.hash(data: der))
    }

    /// `path` must already be the real path (no links, absolute): Chromium hashes the bytes as given.
    static func forPath(_ path: String) -> String {
        fromHash(SHA256.hash(data: Data(path.utf8)))
    }

    /// The first 16 bytes in hex, with the digits 0–f written as the letters a–p.
    static func fromHash(_ digest: SHA256.Digest) -> String {
        let letters = Array("abcdefghijklmnop")
        return String(digest.prefix(16).flatMap { [letters[Int($0 >> 4)], letters[Int($0 & 0x0F)]] })
    }

    /// The key as Chromium reads it: base64, optionally inside PEM markers, spaces and line breaks ignored.
    static func decodeKey(_ key: String) -> Data? {
        let body = key.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body.filter { !$0.isWhitespace })
    }

    /// The path with every link followed (`/tmp` becomes `/private/tmp`). Nil when nothing is there.
    static func realPath(of url: URL) -> String? {
        // Not `resolvingSymlinksInPath`: it takes "/private" off again.
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
