import Foundation
import Observation

/// A space: its own set of pinned + regular tabs, a color/icon, and a profile
/// (cookie/storage jar). Regular tabs are ordered newest-first, like Arc.
@Observable
final class Space: Identifiable {
    let id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var profileID: UUID
    var pinnedTabs: [Tab]
    var tabs: [Tab]
    var selectedTabID: UUID?

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "circle.fill",
        colorHex: String = SpacePalette.colors[0],
        profileID: UUID,
        pinnedTabs: [Tab] = [],
        tabs: [Tab] = [],
        selectedTabID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.profileID = profileID
        self.pinnedTabs = pinnedTabs
        self.tabs = tabs
        self.selectedTabID = selectedTabID
    }

    var allTabs: [Tab] { pinnedTabs + tabs }
    var selectedTab: Tab? { allTabs.first { $0.id == selectedTabID } }

    func contains(_ tab: Tab) -> Bool { allTabs.contains { $0.id == tab.id } }
    func isPinned(_ tab: Tab) -> Bool { pinnedTabs.contains { $0.id == tab.id } }

    var record: SpaceRecord {
        SpaceRecord(
            id: id, name: name, icon: icon, colorHex: colorHex, profileID: profileID,
            pinned: pinnedTabs.map(\.record), tabs: tabs.map(\.record), selectedTabID: selectedTabID
        )
    }
}
