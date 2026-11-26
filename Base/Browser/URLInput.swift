import Foundation

/// Turns whatever the user typed into a URL: either a navigable address or a search.
enum URLInput {
    static func url(from rawInput: String, engine: SearchEngine = .current) -> URL? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        return address(from: input) ?? engine.searchURL(for: input)
    }

    /// The address `rawInput` names, or nil when it reads as a search phrase.
    static func address(from rawInput: String) -> URL? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file", "about", "data", "blob"].contains(scheme) {
            // The blank page is the only "about:" page there is. Chromium reads any other one as
            // one of its internal pages ("about:gpu" is "chrome://gpu"), which Base doesn't open;
            // those, like "chrome://" and "javascript:" addresses, are searched for instead.
            if scheme == "about", input.lowercased() != "about:blank" { return nil }
            return url
        }

        let looksLikeHost = !input.contains(" ") && (
            input.hasPrefix("localhost") ||
            input.range(of: #"^[^\s/:@]+\.[a-zA-Z]{2,}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil ||
            input.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        )
        guard looksLikeHost else { return nil }
        return URL(string: (input.hasPrefix("localhost") ? "http://" : "https://") + input)
    }

    /// An address without its scheme, for menus and labels: `example.com/page`.
    static func displayText(for url: URL) -> String {
        let text = url.absoluteString
        guard let range = text.range(of: "://") else { return text }
        let rest = String(text[range.upperBound...])
        return rest.hasSuffix("/") ? String(rest.dropLast()) : rest
    }
}

extension SearchEngine {
    static var current: SearchEngine {
        UserDefaults.standard.string(forKey: DefaultsKey.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .google
    }
}
