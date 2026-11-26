import Foundation

/// A browser Base knows how to import from. Paths are relative to ~/Library/Application Support.
/// Paths and keychain service names follow yt-dlp's `cookies.py`, browser_cookie3 and
/// steipete/sweet-cookie (for Dia).
nonisolated struct BrowserDescriptor: Sendable, Hashable, Identifiable {
    enum Engine: Sendable, Hashable {
        case chromium(userDataDir: String, keychainService: String)
        case firefox(rootDir: String)
        case safari
    }

    let id: String
    let name: String
    let bundleIdentifier: String
    let engine: Engine

    static let all: [BrowserDescriptor] = [
        chromium("chrome", "Google Chrome", "com.google.Chrome", "Google/Chrome", "Chrome Safe Storage"),
        chromium("arc", "Arc", "company.thebrowser.Browser", "Arc/User Data", "Arc Safe Storage"),
        chromium("dia", "Dia", "company.thebrowser.dia", "Dia/User Data", "Dia Safe Storage"),
        chromium("brave", "Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser", "Brave Safe Storage"),
        chromium("edge", "Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge", "Microsoft Edge Safe Storage"),
        chromium("vivaldi", "Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi", "Vivaldi Safe Storage"),
        chromium("opera", "Opera", "com.operasoftware.Opera", "com.operasoftware.Opera", "Opera Safe Storage"),
        chromium("chromium", "Chromium", "org.chromium.Chromium", "Chromium", "Chromium Safe Storage"),
        BrowserDescriptor(id: "firefox", name: "Firefox", bundleIdentifier: "org.mozilla.firefox", engine: .firefox(rootDir: "Firefox")),
        BrowserDescriptor(id: "safari", name: "Safari", bundleIdentifier: "com.apple.Safari", engine: .safari),
    ]

    private static func chromium(_ id: String, _ name: String, _ bundleID: String, _ dir: String, _ service: String) -> Self {
        BrowserDescriptor(id: id, name: name, bundleIdentifier: bundleID, engine: .chromium(userDataDir: dir, keychainService: service))
    }
}

/// One importable browser profile: its cookie jar, plus where its bookmarks and history live.
nonisolated struct CookieSource: Sendable, Hashable, Identifiable {
    enum Format: Sendable, Hashable {
        case chromium(keychainService: String)
        case firefox
        case safari
    }

    let browserID: String
    let browserName: String
    let profileName: String
    let cookieFile: URL
    let format: Format
    /// The folder holding the profile's other files (bookmarks, history).
    let profileDirectory: URL

    var id: String { cookieFile.path }
    var displayName: String { "\(browserName) — \(profileName)" }

    init(browserID: String = "", browserName: String, profileName: String, cookieFile: URL, format: Format, profileDirectory: URL? = nil) {
        self.browserID = browserID
        self.browserName = browserName
        self.profileName = profileName
        self.cookieFile = cookieFile
        self.format = format
        self.profileDirectory = profileDirectory ?? Self.profileDirectory(forCookieFile: cookieFile)
    }

    /// Chromium keeps cookies in `<Profile>/Network/Cookies` (or `<Profile>/Cookies`); Firefox next to the profile's other files.
    static func profileDirectory(forCookieFile file: URL) -> URL {
        let parent = file.deletingLastPathComponent()
        return parent.lastPathComponent == "Network" ? parent.deletingLastPathComponent() : parent
    }
}

nonisolated struct DiscoveredBrowser: Sendable, Identifiable {
    let descriptor: BrowserDescriptor
    let profiles: [CookieSource]
    var id: String { descriptor.id }
}

/// Finds installed browsers and their profiles. Only lists files; never opens cookie databases.
nonisolated struct BrowserDiscovery {
    var applicationSupport = URL.homeDirectory.appending(path: "Library/Application Support", directoryHint: .isDirectory)
    var safariCookieFiles = [
        URL.homeDirectory.appending(path: "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
        URL.homeDirectory.appending(path: "Library/Cookies/Cookies.binarycookies"),
    ]

    /// Safari's bookmarks and history (both need Full Disk Access).
    var safariDataDirectory = URL.homeDirectory.appending(path: "Library/Safari", directoryHint: .isDirectory)

    private var fm: FileManager { .default }

    func discover() -> [DiscoveredBrowser] {
        BrowserDescriptor.all.compactMap { descriptor in
            let profiles = profiles(for: descriptor)
            return profiles.isEmpty ? nil : DiscoveredBrowser(descriptor: descriptor, profiles: profiles)
        }
    }

    func profiles(for descriptor: BrowserDescriptor) -> [CookieSource] {
        switch descriptor.engine {
        case .chromium(let dir, let service):
            chromiumProfiles(root: applicationSupport.appending(path: dir, directoryHint: .isDirectory))
                .map {
                    CookieSource(
                        browserID: descriptor.id, browserName: descriptor.name, profileName: $0.name,
                        cookieFile: $0.file, format: .chromium(keychainService: service)
                    )
                }
        case .firefox(let dir):
            firefoxProfiles(root: applicationSupport.appending(path: dir, directoryHint: .isDirectory))
                .map { CookieSource(browserID: descriptor.id, browserName: descriptor.name, profileName: $0.name, cookieFile: $0.file, format: .firefox) }
        case .safari:
            safariProfile().map {
                [
                    CookieSource(
                        browserID: descriptor.id, browserName: descriptor.name, profileName: "Default",
                        cookieFile: $0, format: .safari, profileDirectory: safariDataDirectory
                    ),
                ]
            } ?? []
        }
    }

    // MARK: Chromium

    /// Newer Chromium keeps cookies in `<Profile>/Network/Cookies`, older in `<Profile>/Cookies`.
    func chromiumCookieFile(in profileDir: URL) -> URL? {
        ["Network/Cookies", "Cookies"]
            .map { profileDir.appending(path: $0) }
            .first { fm.fileExists(atPath: $0.path) }
    }

    func chromiumProfiles(root: URL) -> [(name: String, file: URL)] {
        guard fm.fileExists(atPath: root.path) else { return [] }

        // Display names live in "Local State" → profile.info_cache.<dir>.name
        var names: [String: String] = [:]
        if let data = try? Data(contentsOf: root.appending(path: "Local State")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (dir, info) in cache {
                names[dir] = (info as? [String: Any])?["name"] as? String
            }
        }

        // Browsers keep internal profiles next to the user's: Arc names one "__ARC_SYSTEM_PROFILE".
        let dirs = Set(names.keys).union(
            ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0 == "Default" || $0.hasPrefix("Profile ") }
        ).filter { !Self.isInternalProfile(directory: $0, name: names[$0]) }
        var result = dirs.sorted { lhs, rhs in
            lhs == "Default" || (rhs != "Default" && lhs.localizedStandardCompare(rhs) == .orderedAscending)
        }.compactMap { dir -> (String, URL)? in
            guard let file = chromiumCookieFile(in: root.appending(path: dir, directoryHint: .isDirectory)) else { return nil }
            return (names[dir] ?? dir, file)
        }

        // Opera keeps a single profile directly in the user data dir.
        if result.isEmpty, let file = chromiumCookieFile(in: root) {
            result = [("Default", file)]
        }
        return result
    }

    static func isInternalProfile(directory: String, name: String?) -> Bool {
        directory == "System Profile" || directory == "Guest Profile" || (name ?? directory).hasPrefix("__")
    }

    // MARK: Firefox

    func firefoxProfiles(root: URL) -> [(name: String, file: URL)] {
        var result: [(String, URL)] = []
        var seen = Set<String>()
        if let ini = try? String(contentsOf: root.appending(path: "profiles.ini"), encoding: .utf8) {
            for section in Self.parseINI(ini) {
                guard let path = section["Path"] else { continue }
                let dir = section["IsRelative"] == "0" ? URL(fileURLWithPath: path) : root.appending(path: path)
                let file = dir.appending(path: "cookies.sqlite")
                guard fm.fileExists(atPath: file.path), seen.insert(file.standardizedFileURL.path).inserted else { continue }
                result.append((section["Name"] ?? dir.lastPathComponent, file))
            }
        }
        let profilesDir = root.appending(path: "Profiles", directoryHint: .isDirectory)
        for dir in (try? fm.contentsOfDirectory(atPath: profilesDir.path)) ?? [] {
            let file = profilesDir.appending(path: dir).appending(path: "cookies.sqlite")
            guard fm.fileExists(atPath: file.path), seen.insert(file.standardizedFileURL.path).inserted else { continue }
            result.append((dir, file))
        }
        return result
    }

    /// Sections of an INI file as key/value dictionaries (section names dropped).
    static func parseINI(_ text: String) -> [[String: String]] {
        var sections: [[String: String]] = []
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("[") {
                sections.append([:])
            } else if let eq = line.firstIndex(of: "="), !sections.isEmpty {
                sections[sections.count - 1][String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
        }
        return sections
    }

    // MARK: Safari

    /// Safari is always installed; its cookie file may be unreadable without Full Disk Access,
    /// which is reported at import time. We still offer it so the user can grant access.
    func safariProfile() -> URL? {
        safariCookieFiles.first { fm.fileExists(atPath: $0.path) } ?? safariCookieFiles.first
    }
}
