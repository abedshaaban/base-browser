import SwiftUI

/// Chromium's developer tools for the tab in front. Each tab has its own tools, docked in the window
/// next to the page they inspect (`DevToolsSplit`) and kept while the tab is in the background.
/// They close with their page: when the tab is closed or suspended, and when Base quits.
enum ChromiumDevTools {
    /// The panels Base's Develop menu can open directly.
    enum Panel: String {
        case elements, console, sources
    }

    /// Opens the tools, or closes them when they are open.
    static func toggle(in store: BrowserStore) {
        guard let tab = store.selectedTab else { return }
        if tab.hasDevTools { close(for: tab) } else { show(in: store) }
    }

    /// Opens the tools (or brings the keyboard to them), on `panel` when one is given and on the
    /// panel they were last on otherwise.
    static func show(_ panel: Panel? = nil, in store: BrowserStore) {
        guard let tab = store.selectedTab else { return }
        let page = store.page(for: tab)
        if let panel { page.showDevToolsPanel(panel.rawValue) } else { page.showDevTools() }
    }

    /// Opens the tools and lets the user pick an element in the page with the pointer.
    static func pickElement(in store: BrowserStore) {
        guard let tab = store.selectedTab else { return }
        store.page(for: tab).pickElementInDevTools()
    }

    /// Closes a tab's tools and hands the keyboard back to its page.
    static func close(for tab: Tab) {
        guard let page = tab.page else { return }
        page.closeDevTools()
        page.focus()
    }
}

/// Which edge of the page area the developer tools are docked to. One choice for every tab,
/// remembered between launches along with their size.
enum DevToolsDock: String {
    case right, bottom

    static let sideKey = "devToolsDockSide"
    static let widthKey = "devToolsWidth"
    static let heightKey = "devToolsHeight"

    /// Neither the page nor the tools get squeezed smaller than this.
    static let minimumSize = 160.0
    static let dividerThickness = 5.0

    /// The size the tools get along the docked edge: what the user chose, within what fits.
    static func toolsSize(wanted: Double, available: Double) -> Double {
        let most = max(available - minimumSize - dividerThickness, minimumSize)
        return min(max(wanted, minimumSize), most)
    }
}
