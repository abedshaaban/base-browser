import AppKit

/// What bringing Arc's sidebar over added.
nonisolated struct ArcImportSummary: Equatable, Sendable {
    var spaces = 0
    /// Pinned tabs, other tabs and favorites.
    var tabs = 0

    var isEmpty: Bool { spaces == 0 && tabs == 0 }
}

extension BrowserStore {
    /// Arc's spaces become spaces, with their icon and theme, their pinned tabs and folders, and their
    /// other tabs; its favorites join the favorites. Everything goes in `profileID`, the profile the
    /// same Arc profile's cookies are imported into. A space Base already has by the same name in that
    /// profile is filled in instead of made twice, and a page a space (or the favorites) already has
    /// isn't added again, so importing once more brings only what is new.
    @discardableResult
    func importArcSidebar(_ sidebar: ArcSidebar, into profileID: UUID) -> ArcImportSummary {
        guard profiles.contains(where: { $0.id == profileID }) else { return ArcImportSummary() }
        let starter = untouchedStarterSpace(in: profileID)
        var summary = ArcImportSummary()
        var imported: [Space] = []

        for arcSpace in sidebar.spaces {
            let name = arcSpace.title
            let space: Space
            if let existing = spaces.first(where: { $0.profileID == profileID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                space = existing
                // The space Base starts with, still as it was, takes Arc's look as well.
                if existing === starter { applyArcLook(of: arcSpace, to: existing) }
            } else {
                space = Space(name: name, colorHex: SpacePalette.colors[spaces.count % SpacePalette.colors.count], profileID: profileID)
                applyArcLook(of: arcSpace, to: space)
                spaces.append(space)
                summary.spaces += 1
            }
            imported.append(space)

            var known = Set(space.allTabs.flatMap { [$0.url, $0.pinnedPage?.url] }.compactMap { $0.map(Bookmark.key(for:)) })
            let earlierFolders = Set(space.allFolders.map(\.folder.id))
            let context = PinnedImport(profileID: profileID, known: known, earlierFolders: earlierFolders)
            summary.tabs += space.editChildren(of: nil) { addPinned(Bookmark.cleaned(arcSpace.pinned), to: &$0, depth: 0, context) }
            for page in Bookmark.cleaned(arcSpace.tabs) {
                guard let url = page.url, known.insert(Bookmark.key(for: url)).inserted else { continue }
                space.tabs.append(importedTab(page.title, url, profileID: profileID, pinned: false))
                summary.tabs += 1
            }
        }

        var knownFavorites = Set(favorites.compactMap { $0.url.map(Bookmark.key(for:)) })
        for page in sidebar.favorites.values.flatMap({ Self.pages(in: Bookmark.cleaned($0)) }) {
            guard let url = page.url, knownFavorites.insert(Bookmark.key(for: url)).inserted else { continue }
            favorites.append(importedTab(page.title, url, profileID: profileID, pinned: false))
            summary.tabs += 1
        }

        // A first launch has an empty "Personal" space nobody has touched; with Arc's spaces in, it
        // would only be in the way.
        if let starter, summary.spaces > 0, !imported.contains(where: { $0 === starter }) {
            spaces.removeAll { $0 === starter }
            if activeSpaceID == starter.id, let first = imported.first { selectSpace(first) }
        }
        scheduleSave()
        return summary
    }

    /// The space a first launch makes, if it is still the only one, empty and as it was made.
    private func untouchedStarterSpace(in profileID: UUID) -> Space? {
        guard spaces.count == 1, let space = spaces.first, space.profileID == profileID, space.name == "Personal",
              space.icon == "person.fill", space.colorHex == SpacePalette.colors[0], space.pinnedItems.isEmpty,
              space.tabs.allSatisfy({ $0.url == nil && $0.isSuspended }) else { return nil }
        return space
    }

    private func applyArcLook(of arcSpace: ArcSidebar.Space, to space: Space) {
        if let icon = Self.spaceIcon(for: arcSpace.icon) { space.icon = icon }
        if let theme = arcSpace.theme { space.theme = theme }
    }

    /// The space a pinned list is being filled for.
    private struct PinnedImport {
        let profileID: UUID
        /// Pages the space has already.
        let known: Set<String>
        /// Its folders from before this import.
        let earlierFolders: Set<UUID>
    }

    /// Adds Arc's pinned pages and folders to `items`, keeping its folders. A folder deeper than
    /// Base's folders go has what it holds put in the folder above. A folder of the same name that
    /// was there before (an earlier import) takes the new pages instead of a second one being made.
    /// Returns the number of tabs added.
    private func addPinned(_ bookmarks: [Bookmark], to items: inout [PinnedItem], depth: Int, _ context: PinnedImport) -> Int {
        var added = 0
        for bookmark in bookmarks {
            if let url = bookmark.url {
                guard !context.known.contains(Bookmark.key(for: url)) else { continue }
                items.append(.tab(importedTab(bookmark.title, url, profileID: context.profileID, pinned: true)))
                added += 1
            } else if depth >= PinnedFolder.maximumDepth {
                added += addPinned(bookmark.children, to: &items, depth: depth, context)
            } else if let folder = items.compactMap(\.folder).first(where: { context.earlierFolders.contains($0.id) && $0.name == bookmark.title }) {
                added += addPinned(bookmark.children, to: &folder.children, depth: depth + 1, context)
            } else {
                // Closed: a sidebar of many open folders is a long list to scroll through.
                let folder = PinnedFolder(name: bookmark.title.isEmpty ? PinnedFolder.defaultName : bookmark.title, isCollapsed: true)
                let count = addPinned(bookmark.children, to: &folder.children, depth: depth + 1, context)
                if count > 0 { items.append(.folder(folder)) }
                added += count
            }
        }
        return added
    }

    /// A tab that hasn't loaded yet: it loads when it is first shown.
    private func importedTab(_ title: String, _ url: URL, profileID: UUID, pinned: Bool) -> Tab {
        let tab = Tab(profileID: profileID, url: url, title: title)
        if pinned { tab.pinnedPage = PinnedPage(url: url, title: title) }
        tab.owner = self
        return tab
    }

    /// The pages in a tree, folders left out: the favorites row has no folders.
    private static func pages(in bookmarks: [Bookmark]) -> [Bookmark] {
        bookmarks.flatMap { $0.isFolder ? pages(in: $0.children) : [$0] }
    }

    /// Arc's icon as a space's: an emoji as it is, one of Arc's icons as the symbol that looks like it.
    static func spaceIcon(for icon: ArcSidebar.Icon?) -> String? {
        switch icon {
        case .emoji(let emoji):
            return SpaceIcon.isEmoji(emoji) ? emoji : nil
        case .symbol(let name):
            let name = name.trimmingCharacters(in: .whitespaces)
            let candidates = [arcSymbols[name.lowercased()], name.lowercased() + ".fill", name.lowercased()].compactMap(\.self)
            return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
        case nil:
            return nil
        }
    }

    /// Arc's icon names whose symbol goes by another name. Others are tried as symbol names.
    private static let arcSymbols = [
        "planet": "globe.americas.fill", "globe": "globe", "earth": "globe.europe.africa.fill", "home": "house.fill",
        "work": "briefcase.fill", "code": "chevron.left.forwardslash.chevron.right", "lightning": "bolt.fill",
        "fire": "flame.fill", "school": "graduationcap.fill", "game": "gamecontroller.fill", "games": "gamecontroller.fill",
        "music": "music.note", "movie": "film.fill", "shopping": "cart.fill", "travel": "airplane", "plane": "airplane",
        "brush": "paintbrush.fill", "art": "paintpalette.fill", "user": "person.fill", "smile": "face.smiling",
        "money": "dollarsign.circle.fill", "chat": "bubble.left.fill", "mail": "envelope.fill", "camera": "camera.fill",
        "coffee": "cup.and.saucer.fill", "plant": "leaf.fill", "rocket": "paperplane.fill", "lab": "flask.fill",
    ]
}
