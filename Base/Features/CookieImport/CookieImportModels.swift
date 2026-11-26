import Foundation

/// A cookie read from another browser, normalized across Chromium / Firefox / Safari.
nonisolated struct ImportedCookie: Sendable, Hashable {
    enum SameSite: Sendable, Hashable { case unspecified, none, lax, strict }

    var name: String
    var value: String
    /// As stored by the source browser. A leading dot means "domain cookie" (sent to subdomains too).
    var domain: String
    var path: String
    /// `nil` = session cookie.
    var expires: Date?
    var isSecure: Bool
    var isHTTPOnly: Bool
    var sameSite: SameSite = .unspecified

    /// Domain without the leading dot, lowercased.
    var host: String {
        (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
    }

    func isExpired(at now: Date = .now) -> Bool {
        guard let expires else { return false }
        return expires <= now
    }

    /// Converts to an `HTTPCookie` suitable for `WKHTTPCookieStore`.
    var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path.isEmpty ? "/" : path,
            .version: "0",
        ]
        if let expires { properties[.expires] = expires } else { properties[.discard] = "TRUE" }
        if isSecure { properties[.secure] = "TRUE" }
        if isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        switch sameSite {
        case .lax: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
        case .strict: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
        case .none, .unspecified: break
        }
        return HTTPCookie(properties: properties)
    }
}

/// Result of reading a cookie database.
nonisolated struct CookieReadResult: Sendable {
    var cookies: [ImportedCookie] = []
    /// Rows that couldn't be decrypted or decoded.
    var unreadable = 0
}

/// "Only import cookies for: github.com, google.com". Empty = everything.
nonisolated struct DomainFilter: Sendable {
    let domains: [String]

    init(_ text: String) {
        domains = text
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty }
    }

    var isEmpty: Bool { domains.isEmpty }

    func matches(_ cookie: ImportedCookie) -> Bool {
        guard !domains.isEmpty else { return true }
        let host = cookie.host
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

nonisolated enum CookieImportError: LocalizedError, Equatable {
    case databaseNotFound(String)
    case fullDiskAccessRequired
    case keychainDenied(service: String)
    /// macOS turned the request down by itself, without showing its "allow access" question.
    case keychainRefused(service: String)
    /// The app's files changed while it was running, which makes macOS refuse keychain requests.
    case appChangedWhileRunning
    case keychainItemNotFound(service: String)
    case keychainFailure(service: String, status: Int32)
    case database(String)
    case invalidFormat(String)

    var errorDescription: String? {
        switch self {
        case .databaseNotFound(let path):
            "Nothing to import was found at \(path)."
        case .fullDiskAccessRequired:
            "Base needs Full Disk Access to read Safari's data. Grant it in System Settings → Privacy & Security → Full Disk Access, then try again."
        case .keychainDenied(let service):
            "Keychain access to “\(service)” was denied. Try again and choose “Allow” when macOS asks."
        case .keychainRefused(let service):
            "macOS refused access to “\(service)” without asking. Quit and reopen Base, then try again."
        case .appChangedWhileRunning:
            "Base was updated while it was open, so macOS won’t let it ask for your keychain. Quit and reopen Base, then import again."
        case .keychainItemNotFound(let service):
            "The keychain item “\(service)” wasn't found. Open the browser once so it creates its encryption key."
        case .keychainFailure(let service, let status):
            "Couldn't read “\(service)” from the keychain (error \(status))."
        case .database(let message):
            "Couldn't read the browser's data: \(message)"
        case .invalidFormat(let message):
            "The file has an unexpected format: \(message)"
        }
    }
}
