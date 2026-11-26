import Foundation

/// The rules Base adds on top of Chromium's own for what a page may do: where a tab may go, who a
/// permission question names, what a sign-in prompt may claim. No UI in here, so it can be tested.
nonisolated enum ChromiumSafety {
    // MARK: Where a tab may go

    enum Navigation: Equatable {
        /// Chromium loads it (and applies its own rules about what a page may open).
        case load
        /// Never loaded in a tab, whoever asks.
        case refuse
        /// Not a page: a link for another app (`mailto:`, `zoommtg:`…). `ExternalURLPolicy` decides.
        case external
    }

    /// Chromium's own pages: `chrome://gpu`, `chrome://net-export`, `chrome://inspect`, the developer
    /// tools' address, `view-source:`. They show and change the browser's insides. Chromium keeps web
    /// pages away from them; Base goes further and loads them in no tab at all, since it has no
    /// screen that needs one and a tab is where a person can be talked into opening things.
    static let internalSchemes: Set<String> = [
        "chrome", "chrome-untrusted", "chrome-search", "chrome-native", "chrome-devtools", "devtools", "view-source",
    ]

    /// What Chromium shows in a tab itself.
    static let pageSchemes: Set<String> = [
        "http", "https", "file", "about", "data", "blob", "javascript", "filesystem", "ws", "wss",
        // The built-in PDF viewer, and the page Chromium puts up when a load fails.
        "chrome-extension", "chrome-error",
    ]

    static func navigation(to address: String) -> Navigation {
        guard let scheme = scheme(of: address) else { return .load }
        if internalSchemes.contains(scheme) { return .refuse }
        if scheme == "about" {
            // Chromium reads "about:gpu" as "chrome://gpu". Only the blank page is a page.
            guard let colon = address.firstIndex(of: ":") else { return .refuse }
            let name = address[address.index(after: colon)...].prefix { $0 != "?" && $0 != "#" }.lowercased()
            return ["blank", "srcdoc"].contains(name) ? .load : .refuse
        }
        return pageSchemes.contains(scheme) ? .load : .external
    }

    /// The scheme of an address, read from the text itself so that an address Foundation can't parse
    /// is still judged by what Chromium will take it for.
    static func scheme(of address: String) -> String? {
        let trimmed = address.drop { $0.isWhitespace || $0.isNewline }
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let scheme = trimmed[..<colon].lowercased()
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789+-.")
        guard let first = scheme.first, first.isLetter, scheme.allSatisfy(allowed.contains) else { return nil }
        return scheme
    }

    // MARK: Who is asking

    /// "https://example.com:8443" for an address. Nil when it has no site of its own (`about:blank`,
    /// `data:`, a file, a sandboxed frame).
    static func origin(of address: String?) -> String? {
        guard let address, let components = URLComponents(string: address), let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host)" + (components.port.map { ":\($0)" } ?? "")
    }

    static func host(of address: String?) -> String? {
        guard let address, let host = URLComponents(string: address)?.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// Who a permission question names: the site that asks, and the page it sits in when that is a
    /// different site (a frame from elsewhere must not be passed off as the page around it).
    static func requester(origin: String, pageAddress: String?) -> (host: String?, embeddedIn: String?) {
        let pageHost = host(of: pageAddress)
        guard let asking = host(of: origin) else { return (pageHost, nil) }
        return (asking, self.origin(of: origin) == self.origin(of: pageAddress) ? nil : pageHost)
    }

    /// What the sites in one page were allowed during this visit, kept apart by who asked: a frame
    /// from another site, or the next site the tab goes to, starts with nothing.
    struct Grants {
        private var bySite: [String: Set<String>] = [:]

        private static func key(origin: String, pageAddress: String?) -> String? {
            // A requester with no site of its own can't be told apart from the next one: never remembered.
            guard let asking = ChromiumSafety.origin(of: origin) else { return nil }
            return asking + " in " + (ChromiumSafety.origin(of: pageAddress) ?? "-")
        }

        func covers(_ permissions: [String], origin: String, pageAddress: String?) -> Bool {
            guard !permissions.isEmpty, let key = Self.key(origin: origin, pageAddress: pageAddress) else { return false }
            return Set(permissions).isSubset(of: bySite[key] ?? [])
        }

        mutating func allow(_ permissions: [String], origin: String, pageAddress: String?) {
            guard let key = Self.key(origin: origin, pageAddress: pageAddress) else { return }
            bySite[key, default: []].formUnion(permissions)
        }

        mutating func reset() {
            bySite = [:]
        }
    }

    // MARK: Sign-in prompts

    /// The server as a sign-in prompt names it: the port is part of who is asking unless it is the
    /// usual one for the kind of address.
    static func serverName(host: String, port: Int, address: String) -> String {
        let usual = ["http": 80, "ws": 80, "https": 443, "wss": 443][scheme(of: address) ?? ""]
        return port <= 0 || port == usual ? host : "\(host):\(port)"
    }

    /// Whether a password typed for something fetched from `address` travels encrypted.
    static func isEncrypted(_ address: String) -> Bool {
        ["https", "wss"].contains(scheme(of: address) ?? "")
    }

    /// Whether the server asking for a password is the site the tab shows or is on its way to. A
    /// picture or frame from some other site asking under the page's address bar is how passwords
    /// for the wrong site get typed, so those are not asked about at all.
    static func signInBelongsToPage(address: String, pageAddresses: [String?]) -> Bool {
        guard let asking = origin(of: address) else { return false }
        return pageAddresses.contains { origin(of: $0) == asking }
    }
}
