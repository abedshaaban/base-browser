import Foundation
import Observation

/// A space: its own tabs, a color/icon, and a profile (cookie/storage jar). Under the favorites grid
/// that every space shares (`BrowserStore.favorites`), its tabs sit in two places: the pinned list
/// with its folders (`pinnedItems`, "Pin to Space", see PinnedItems.swift), and the regular tabs,
/// which are ordered newest-first, like Arc.
@Observable
final class Space: Identifiable {
    let id: UUID
    var name: String
    var icon: String
    var colorHex: String
    /// How strongly `colorHex` tints the window: a multiple of the usual tint (`SpaceTint`).
    var tintIntensity: Double
    var profileID: UUID
    /// The tabs and folders pinned to the space, listed as rows between its name and "New Tab".
    /// They are never archived, and their × puts the page away instead of closing them.
    var pinnedItems: [PinnedItem]
    /// Folds the pinned list away under the space's name, the way a folder folds its tabs away.
    var isPinnedListCollapsed: Bool
    var tabs: [Tab]
    /// The tab showing while this space is active: one of its own, or a favorite.
    var selectedTabID: UUID?

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "circle.fill",
        colorHex: String = SpacePalette.colors[0],
        tintIntensity: Double = SpaceTint.standard,
        profileID: UUID,
        pinnedItems: [PinnedItem] = [],
        isPinnedListCollapsed: Bool = false,
        tabs: [Tab] = [],
        selectedTabID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.tintIntensity = SpaceTint.clamped(tintIntensity)
        self.profileID = profileID
        self.pinnedItems = pinnedItems
        self.isPinnedListCollapsed = isPinnedListCollapsed
        self.tabs = tabs
        self.selectedTabID = selectedTabID
    }

    /// The space's own tabs in sidebar order: the pinned list (folders included), then regular tabs.
    /// Favorites aren't among them; `BrowserStore.tabs(in:)` puts them in front.
    var allTabs: [Tab] { pinnedListTabs + tabs }

    /// Finds one of the space's own tabs. This runs in view bodies and on every store change, so it
    /// searches in place instead of building `allTabs`.
    func tab(id: UUID) -> Tab? {
        tabs.first { $0.id == id } ?? pinnedListTab(id: id)
    }

    func contains(_ tab: Tab) -> Bool {
        self.tab(id: tab.id) != nil
    }

    var record: SpaceRecord {
        SpaceRecord(
            id: id, name: name, icon: icon, colorHex: colorHex, profileID: profileID,
            tabs: tabs.map { $0.record(in: profileID) }, selectedTabID: selectedTabID,
            pinnedItems: pinnedItems.map { $0.record(in: profileID) },
            isPinnedListCollapsed: isPinnedListCollapsed ? true : nil,
            tintIntensity: tintIntensity == SpaceTint.standard ? nil : tintIntensity
        )
    }
}
