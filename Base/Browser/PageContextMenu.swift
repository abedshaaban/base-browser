import AppKit
import WebKit

/// Rewrites WebKit's default context menu into a browser's: "…in New Window" items become tab
/// actions, downloads go through the downloads list, web search uses the chosen search engine,
/// and the page itself gets Save, Print and View Source.
struct PageContextMenu {
    let info: PageContextInfo
    let tab: Tab
    let store: BrowserStore

    /// WebKit's (unpublished but stable) menu item identifiers.
    enum WebKitItem: String {
        case openLinkInNewWindow = "WKMenuItemIdentifierOpenLinkInNewWindow"
        case downloadLinkedFile = "WKMenuItemIdentifierDownloadLinkedFile"
        case copyLink = "WKMenuItemIdentifierCopyLink"
        case openImageInNewWindow = "WKMenuItemIdentifierOpenImageInNewWindow"
        case downloadImage = "WKMenuItemIdentifierDownloadImage"
        case copyImage = "WKMenuItemIdentifierCopyImage"
        case openMediaInNewWindow = "WKMenuItemIdentifierOpenMediaInNewWindow"
        case downloadMedia = "WKMenuItemIdentifierDownloadMedia"
        case openFrameInNewWindow = "WKMenuItemIdentifierOpenFrameInNewWindow"
        case searchWeb = "WKMenuItemIdentifierSearchWeb"
        case reload = "WKMenuItemIdentifierReload"
    }

    func customize(_ menu: NSMenu) {
        if let link = info.linkURL { customizeLink(link, in: menu) }
        if let image = info.imageURL { customizeImage(image, in: menu) }
        customizeMediaAndFrame(in: menu)
        if let selection = info.selection { customizeSelection(selection, in: menu) }
        if info.linkURL == nil, info.imageURL == nil, info.mediaURL == nil, info.selection == nil, let pageURL = tab.url {
            insert(after: .reload, in: menu, pageItems(for: pageURL))
        }
        removeDuplicateSeparators(in: menu)
    }

    // MARK: What was clicked

    private func customizeLink(_ link: URL, in menu: NSMenu) {
        guard Self.opensInTab(link, from: tab.url) else {
            // mailto:, tel:, javascript: … nothing a tab could show (or should, coming from a web page).
            replace(.openLinkInNewWindow, in: menu, with: [])
            replace(.downloadLinkedFile, in: menu, with: [])
            if let address = Self.emailAddress(in: link) {
                insert(after: .copyLink, in: menu, [item("Copy Email Address", symbol: "envelope") { copy(address) }])
            }
            return
        }
        replaceOrInsert(.openLinkInNewWindow, in: menu, with: linkItems(for: link))
        if Self.canDownload(link) {
            replace(.downloadLinkedFile, in: menu, with: [item("Download Linked File", symbol: "arrow.down.circle") { download(link) }])
        }
    }

    private func customizeImage(_ image: URL, in menu: NSMenu) {
        let opensImage = Self.opensInTab(image, from: tab.url) || image.absoluteString.lowercased().hasPrefix("data:image/")
        replace(.openImageInNewWindow, in: menu, with: opensImage
            ? [item("Open Image in New Tab", symbol: "photo.on.rectangle") { open(image, select: true) }]
            : [])
        if Self.canDownload(image) {
            replace(.downloadImage, in: menu, with: [item("Save Image to Downloads", symbol: "arrow.down.circle") { download(image) }])
        }
        insert(after: .copyImage, in: menu, [item("Copy Image Address", symbol: "link") { copy(image.absoluteString) }])
    }

    private func customizeMediaAndFrame(in menu: NSMenu) {
        let kind = info.mediaIsAudio ? "Audio" : "Video"
        // Streams (blob: addresses) only exist inside their page, so they can't be opened or saved elsewhere.
        if let media = info.mediaURL, Self.canDownload(media) {
            replace(.openMediaInNewWindow, in: menu, with: [item("Open \(kind) in New Tab", symbol: "play.rectangle") { open(media, select: true) }])
            replace(.downloadMedia, in: menu, with: [item("Download \(kind)", symbol: "arrow.down.circle") { download(media) }])
        } else {
            replace(.openMediaInNewWindow, in: menu, with: [])
        }
        if let frame = info.frameURL, Self.canDownload(frame) {
            replace(.openFrameInNewWindow, in: menu, with: [item("Open Frame in New Tab", symbol: "rectangle.on.rectangle") { open(frame, select: true) }])
        } else {
            replace(.openFrameInNewWindow, in: menu, with: [])
        }
    }

    private func customizeSelection(_ selection: String, in menu: NSMenu) {
        replace(.searchWeb, in: menu, with: selectionItems(for: selection))
    }

    func selectionItems(for selection: String) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        // Selected text that is an address: offer to go there, as well as searching for it.
        if selection.count <= 2000, let address = URLInput.address(from: selection), Self.canDownload(address) {
            items.append(item("Go to \(Self.shortened(URLInput.displayText(for: address)))", symbol: "arrow.up.right") { open(address, select: true) })
        }
        let engine = SearchEngine.current
        // WebKit only offers web search when the click was on the selection.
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
        let otherSpaces = store.spaces.filter { $0.id != store.space(containing: tab)?.id }
        if !otherSpaces.isEmpty {
            let submenu = NSMenu()
            for space in otherSpaces {
                let spaceItem = item(space.name) { store.openTab(url: url, in: space, select: true) }
                spaceItem.image = NSImage(systemSymbolName: space.icon, accessibilityDescription: nil)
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
            item("View Page Source", symbol: "chevron.left.forwardslash.chevron.right") {
                if let webView = tab.webView { WebInspector.showSources(for: webView) }
                tab.page?.viewSource()
            },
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
        store.openTab(url: url, in: store.space(containing: tab), select: select, after: tab)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Downloads with the page's cookies, and names the page as the referrer (some sites refuse otherwise).
    func download(_ url: URL) {
        // Chromium sends the page's cookies and referrer by itself.
        tab.page?.downloadAddress(url.absoluteString)
        guard let webView = tab.webView else { return }
        var request = URLRequest(url: url)
        if let page = webView.url, let referrer = Self.referrer(for: url, from: page) {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        Task {
            let download = await webView.startDownload(using: request)
            DownloadManager.shared.track(download, isPrivate: store.isPrivate)
        }
    }

    /// What a browser sends by default ("strict-origin-when-cross-origin"): the full address to the
    /// same site, only the origin to another one, and nothing when leaving https for http.
    /// Sign-in details and the fragment never leave.
    static func referrer(for target: URL, from page: URL) -> String? {
        guard canDownload(page), canDownload(target), var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        if page.scheme?.lowercased() == "https", target.scheme?.lowercased() != "https" { return nil }
        components.user = nil
        components.password = nil
        components.fragment = nil
        let sameOrigin = page.scheme?.lowercased() == target.scheme?.lowercased()
            && page.host()?.lowercased() == target.host()?.lowercased() && page.port == target.port
        if !sameOrigin {
            components.path = "/"
            components.query = nil
        }
        return components.string
    }

    // MARK: Menu editing

    private func index(of id: WebKitItem, in menu: NSMenu) -> Int? {
        menu.items.firstIndex { $0.identifier?.rawValue == id.rawValue }
    }

    private func replace(_ id: WebKitItem, in menu: NSMenu, with items: [NSMenuItem]) {
        guard let index = index(of: id, in: menu) else { return }
        menu.removeItem(at: index)
        for (offset, item) in items.enumerated() { menu.insertItem(item, at: index + offset) }
    }

    /// Replaces WebKit's item, or puts ours at the top if WebKit didn't provide one.
    private func replaceOrInsert(_ id: WebKitItem, in menu: NSMenu, with items: [NSMenuItem]) {
        if index(of: id, in: menu) != nil {
            replace(id, in: menu, with: items)
        } else {
            for (offset, item) in items.enumerated() { menu.insertItem(item, at: offset) }
        }
    }

    private func insert(after id: WebKitItem, in menu: NSMenu, _ items: [NSMenuItem]) {
        guard let index = index(of: id, in: menu) else { return }
        for (offset, item) in items.enumerated() { menu.insertItem(item, at: index + 1 + offset) }
    }

    private func removeDuplicateSeparators(in menu: NSMenu) {
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, previousWasSeparator { menu.removeItem(item) } else { previousWasSeparator = item.isSeparatorItem }
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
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
private final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc func invoke() { handler() }
}
