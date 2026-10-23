import Foundation

/// Turns whatever the user typed into a URL: either a navigable address or a search.
enum URLInput {
    static func url(from rawInput: String, engine: SearchEngine = .current) -> URL? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file", "about", "data", "blob"].contains(scheme) {
            return url
        }

        let looksLikeHost = !input.contains(" ") && (
            input.hasPrefix("localhost") ||
            input.range(of: #"^[^\s/]+\.[a-zA-Z]{2,}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil ||
            input.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        )
        if looksLikeHost, let url = URL(string: (input.hasPrefix("localhost") ? "http://" : "https://") + input) {
            return url
        }
        return engine.searchURL(for: input)
    }
}

extension SearchEngine {
    static var current: SearchEngine {
        UserDefaults.standard.string(forKey: DefaultsKey.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .google
    }
}
