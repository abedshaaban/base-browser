import AppKit

/// The page's right-click menu: Chromium reports what was clicked and Base builds the whole menu
/// (see `chromiumMenu`). Links open in tabs, downloads go through the downloads list, web search
/// uses the chosen search engine, and the page itself gets Save, Print and View Source.
struct PageContextMenu {
    let tab: Tab
    let store: BrowserStore

    func selectionItems(for selection: String) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        // Selected text that is an address: offer to go there, as well as searching for it.
        if selection.count <= 2000, let address = URLInput.address(from: selection), Self.canDownload(address) {
            items.append(item("Go to \(Self.shortened(URLInput.displayText(for: address)))", symbol: "arrow.up.right") { open(address, select: true) })
        }
        let engine = SearchEngine.current
        items.append(item("Search \(engine.title) for “\(Self.shortened(selection))”", symbol: "magnifyingglass") {
            if let url = engine.searchURL(for: selection) { open(url, select: true) }
        })
        return items
    }

    func linkItems(for url: URL) -> [NSMenuItem] {
        var items = [
            item("Open Link in New Tab", symbol: "plus.square.on.square") { open(url, select: true) },
            item("Open Link in Background Tab", symbol: "square.stack") { open(url, select: false) },
        ]
        let otherSpaces = store.spaces.filter { $0.id != store.space(showing: tab)?.id }
        if !otherSpaces.isEmpty {
            let submenu = NSMenu()
            for space in otherSpaces {
                let spaceItem = item(space.name) { store.openTab(url: url, in: space, select: true) }
                spaceItem.image = SpaceIcon.menuImage(space.icon)
                submenu.addItem(spaceItem)
            }
            let parent = NSMenuItem(title: "Open Link in Space", action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
            parent.submenu = submenu
            items.append(parent)
        }
        if !store.isPrivate, Self.canDownload(url), let openPrivately = PrivateWindow.openLink {
            items.append(item("Open Link in Private Window", symbol: "eye.slash") { openPrivately(url) })
        }
        items.append(.separator())
        return items
    }

    /// Shown when the click was on the page itself rather than on a link, image or selection.
    func pageItems(for pageURL: URL) -> [NSMenuItem] {
        [
            .separator(),
            item("Save Page As…", symbol: "square.and.arrow.down") { store.savePage() },
            item("Print…", symbol: "printer") { store.printPage() },
            .separator(),
            item("Copy Page Link", symbol: "link") { copy(pageURL.absoluteString) },
            item("View Page Source", symbol: "chevron.left.forwardslash.chevron.right") { tab.page?.viewSource() },
        ]
    }

    // MARK: Rules

    /// Links a page may send to a new tab. A web page can't point the menu at files on this Mac,
    /// or at `data:` and `blob:` pages that would open with no real address; a local page can
    /// link to other local files.
    static func opensInTab(_ url: URL, from page: URL?) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": true
        case "file": page?.isFileURL == true
        default: false
        }
    }

    /// Addresses that can be fetched again from outside the page they appeared on.
    static func canDownload(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// `mailto:a@b.com?subject=Hi` → `a@b.com`.
    static func emailAddress(in url: URL) -> String? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        let rest = url.absoluteString.dropFirst("mailto:".count)
        let address = rest.prefix { $0 != "?" }
        let decoded = String(address).removingPercentEncoding ?? String(address)
        return decoded.isEmpty ? nil : decoded
    }

    static func shortened(_ text: String, to limit: Int = 30) -> String {
        text.count > limit ? text.prefix(limit) + "…" : text
    }

    // MARK: Actions

    func open(_ url: URL, select: Bool) {
        store.openTab(url: url, in: store.space(showing: tab), select: select, after: tab)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Downloads through the page, which sends its cookies and names itself as the referrer (some
    /// sites refuse otherwise).
    func download(_ url: URL) {
        tab.page?.downloadAddress(url.absoluteString)
    }

    func item(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: "")
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        item.target = target
        item.representedObject = target
        return item
    }
}

/// Target for closure-based menu items; kept alive via the item's `representedObject` (targets are weak).
final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc func invoke() { handler() }
}
