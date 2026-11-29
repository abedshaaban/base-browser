import Foundation

/// Arc's sidebar as Base can use it: every space with its look, its pinned tabs and folders and its
/// other ("Today") tabs, and the favorites row. Arc keeps no bookmarks; this is what people keep.
nonisolated struct ArcSidebar: Sendable {
    nonisolated struct Space: Sendable {
        var title: String
        var icon: Icon?
        /// Nil for a space left in Arc's default look.
        var theme: SpaceTheme?
        /// The Chromium profile folder its tabs are signed in with: "Default", "Profile 1"…
        var profile: String
        /// Pinned tabs and folders, as pages and folders.
        var pinned: [Bookmark]
        /// The tabs below the pinned ones, top first.
        var tabs: [Bookmark]
    }

    nonisolated enum Icon: Sendable, Equatable {
        case emoji(String)
        /// One of Arc's own icon names ("planet"), which Base matches to a symbol of its own.
        case symbol(String)
    }

    var spaces: [Space] = []
    /// Arc has a favorites row per profile, keyed by its folder as `Space.profile`.
    var favorites: [String: [Bookmark]] = [:]

    /// The spaces and favorites of one profile: what a profile's cookies sign in.
    func profile(_ directory: String) -> ArcSidebar {
        ArcSidebar(spaces: spaces.filter { $0.profile == directory }, favorites: favorites.filter { $0.key == directory })
    }
}

/// Reads `<Application Support>/Arc/StorableSidebar.json`.
nonisolated enum ArcSidebarReader {
    /// More entries than anyone's sidebar holds.
    static let maxNodes = 50_000
    static let defaultProfile = "Default"

    static func read(_ data: Data) throws -> ArcSidebar {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = (json["sidebar"] as? [String: Any])?["containers"] as? [Any],
              let container = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["items"] != nil }) else {
            throw CookieImportError.invalidFormat("not an Arc sidebar file")
        }
        // `items` and `spaces` alternate ids and objects; only the objects matter.
        var items: [String: [String: Any]] = [:]
        for case let item as [String: Any] in container["items"] as? [Any] ?? [] {
            if let id = item["id"] as? String { items[id] = item }
        }

        // The file names children by id, so a damaged one can loop or list a folder under itself many
        // times over: don't follow an id that is already being read, and stop at a sane total.
        var open: Set<String> = []
        var budget = maxNodes
        func contents(of id: String, depth: Int) -> [Bookmark] {
            guard depth < 40, budget > 0, !open.contains(id), let item = items[id] else { return [] }
            open.insert(id)
            defer { open.remove(id) }
            return (item["childrenIds"] as? [Any] ?? []).compactMap { $0 as? String }.flatMap { node($0, depth: depth + 1) }
        }
        func node(_ id: String, depth: Int) -> [Bookmark] {
            guard budget > 0, let item = items[id] else { return [] }
            budget -= 1
            let data = item["data"] as? [String: Any] ?? [:]
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let tab = data["tab"] as? [String: Any] {
                guard let url = (tab["savedURL"] as? String).flatMap(URL.init(string:)) else { return [] }
                return [.page(title ?? tab["savedTitle"] as? String ?? "", url)]
            }
            let children = contents(of: id, depth: depth)
            // A folder ("list"). Anything else holding tabs (a split view) has its tabs side by side.
            return data["list"] != nil ? [.folder(title ?? "Folder", children)] : children
        }

        var sidebar = ArcSidebar()
        for (marker, id) in pairs(container["topAppsContainerIDs"]) {
            sidebar.favorites[profile(marker), default: []] += contents(of: id, depth: 0)
        }
        for case let space as [String: Any] in container["spaces"] as? [Any] ?? [] {
            // ["pinned", <id>, "unpinned", <id>]; newer files also say it as [{"pinned": {}}, <id>, …].
            var lists: [String: String] = [:]
            for key in ["newContainerIDs", "containerIDs"] {
                for (marker, id) in pairs(space[key]) {
                    if let name = (marker as? String) ?? (marker as? [String: Any])?.keys.first, lists[name] == nil { lists[name] = id }
                }
            }
            let info = space["customInfo"] as? [String: Any]
            let title = (space["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            sidebar.spaces.append(ArcSidebar.Space(
                title: title.isEmpty ? "Space" : title,
                icon: icon(info?["iconType"] as? [String: Any]),
                theme: theme(info?["windowTheme"] as? [String: Any]),
                profile: profile(space["profile"]),
                pinned: lists["pinned"].map { contents(of: $0, depth: 0) } ?? [],
                tabs: lists["unpinned"].map { contents(of: $0, depth: 0) } ?? []
            ))
        }
        return sidebar
    }

    /// A list that alternates a marker and an id, as pairs.
    private static func pairs(_ list: Any?) -> [(marker: Any, id: String)] {
        let list = list as? [Any] ?? []
        return stride(from: 0, to: list.count - 1, by: 2).compactMap { index in
            (list[index + 1] as? String).map { (list[index], $0) }
        }
    }

    /// `{"default": true}` is the "Default" folder; `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}` names another.
    static func profile(_ value: Any?) -> String {
        string(forKey: "directoryBasename", in: value, depth: 0) ?? defaultProfile
    }

    // MARK: Look

    /// `{"emoji_v2": "📸"}` or `{"icon": "planet"}`. Older files have only `emoji`, a number that is
    /// the emoji's code point for the pictographs (128248 is 📸) but something else below them.
    static func icon(_ type: [String: Any]?) -> ArcSidebar.Icon? {
        guard let type else { return nil }
        if let emoji = type["emoji_v2"] as? String, !emoji.isEmpty { return .emoji(emoji) }
        if let code = type["emoji"] as? Int, code >= 0x1F300, let scalar = Unicode.Scalar(code) { return .emoji(String(Character(scalar))) }
        if let name = type["icon"] as? String, !name.isEmpty { return .symbol(name) }
        return nil
    }

    /// Arc's theme as a space's: the color it was picked as, how strongly it covers the sidebar
    /// (Arc's 0…1 is Base's usual wash up to the color filling the sidebar), its grain, and whether
    /// it is a light or a dark theme.
    static func theme(_ windowTheme: [String: Any]?) -> SpaceTheme? {
        guard let windowTheme else { return nil }
        let background = windowTheme["background"]
        let palette = windowTheme["primaryColorPalette"] as? [String: Any]
        guard let color = color(palette?["midTone"]) ?? firstColor(in: background, depth: 0) ?? color(palette?["shaded"]) else { return nil }
        let strength = number(forKey: "intensityFactor", in: background, depth: 0)
        let appearance: SpaceAppearance = switch string(forKey: "translucencyStyle", in: background, depth: 0) {
        case "light": .light
        case "dark": .dark
        default: .auto
        }
        return SpaceTheme(
            colorHex: color.hex,
            intensity: SpaceTint.clamped(strength.map { SpaceTint.standard + min(max($0, 0), 1) } ?? SpaceTint.standard),
            appearance: appearance,
            grain: SpaceTheme.clampedGrain(number(forKey: "noiseFactor", in: background, depth: 0) ?? 0)
        )
    }

    private static func color(_ value: Any?) -> SpaceColor? {
        guard let parts = value as? [String: Any], let red = parts["red"] as? Double, let green = parts["green"] as? Double,
              let blue = parts["blue"] as? Double else { return nil }
        return SpaceColor(red: red, green: green, blue: blue)
    }

    // The theme nests its parts deeply, and differently for a single color, a gradient or an image:
    // these find one of a kind at any depth.

    private static func firstColor(in value: Any?, depth: Int) -> SpaceColor? {
        if let color = color(value) { return color }
        guard depth < 12 else { return nil }
        return children(of: value).lazy.compactMap { firstColor(in: $0, depth: depth + 1) }.first
    }

    private static func number(forKey key: String, in value: Any?, depth: Int) -> Double? {
        if let number = (value as? [String: Any])?[key] as? Double { return number }
        guard depth < 12 else { return nil }
        return children(of: value).lazy.compactMap { number(forKey: key, in: $0, depth: depth + 1) }.first
    }

    private static func string(forKey key: String, in value: Any?, depth: Int) -> String? {
        if let string = (value as? [String: Any])?[key] as? String { return string }
        guard depth < 12 else { return nil }
        return children(of: value).lazy.compactMap { string(forKey: key, in: $0, depth: depth + 1) }.first
    }

    private static func children(of value: Any?) -> [Any] {
        if let list = value as? [Any] { return list }
        // Sorted, so the same file always gives the same answer.
        return (value as? [String: Any])?.sorted { $0.key < $1.key }.map(\.value) ?? []
    }
}
