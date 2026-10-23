import AppKit
import WebKit

/// What was under the pointer when the page's context menu opened.
/// Reported by an injected script just before WebKit shows the menu.
struct PageContextInfo {
    var linkURL: URL?
    var imageURL: URL?
    var selection: String?
}

/// WKWebView with a browser-style context menu (open in new / background tab, other spaces, etc.).
final class BrowserWebView: WKWebView {
    weak var tab: Tab?
    var contextInfo = PageContextInfo()

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        if let tab, let store = tab.owner {
            PageContextMenu(info: contextInfo, tab: tab, store: store).customize(menu)
        }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        contextInfo = PageContextInfo()
    }
}

/// Receives `contextmenu` details from the page (in an isolated content world).
final class ContextMenuBridge: NSObject, WKScriptMessageHandler {
    private static let name = "baseContextMenu"

    private static let script = """
    document.addEventListener('contextmenu', (event) => {
      const element = event.composedPath().find((node) => node instanceof Element);
      const link = element?.closest('a[href]');
      const image = element?.closest('img');
      window.webkit.messageHandlers.\(name).postMessage({
        link: link ? link.href : null,
        image: image ? (image.currentSrc || image.src) : null,
        selection: String(window.getSelection() || '')
      });
    }, true);
    """

    static func install(in configuration: WKWebViewConfiguration) {
        let controller = configuration.userContentController
        controller.add(ContextMenuBridge(), contentWorld: .defaultClient, name: name)
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
        ))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView as? BrowserWebView, let body = message.body as? [String: Any] else { return }
        let selection = (body["selection"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        webView.contextInfo = PageContextInfo(
            linkURL: (body["link"] as? String).flatMap(URL.init(string:)),
            imageURL: (body["image"] as? String).flatMap(URL.init(string:)),
            selection: selection?.isEmpty == false ? selection : nil
        )
    }
}

/// Rewrites WebKit's default context menu: "…in New Window" items become tab actions,
/// and web search uses the browser's search engine.
private struct PageContextMenu {
    let info: PageContextInfo
    let tab: Tab
    let store: BrowserStore

    /// WebKit's (unpublished but stable) menu item identifiers.
    private enum WebKitItem: String {
        case openLinkInNewWindow = "WKMenuItemIdentifierOpenLinkInNewWindow"
        case copyLink = "WKMenuItemIdentifierCopyLink"
        case openImageInNewWindow = "WKMenuItemIdentifierOpenImageInNewWindow"
        case copyImage = "WKMenuItemIdentifierCopyImage"
        case openMediaInNewWindow = "WKMenuItemIdentifierOpenMediaInNewWindow"
        case openFrameInNewWindow = "WKMenuItemIdentifierOpenFrameInNewWindow"
        case searchWeb = "WKMenuItemIdentifierSearchWeb"
        case reload = "WKMenuItemIdentifierReload"
    }

    func customize(_ menu: NSMenu) {
        if let link = info.linkURL {
            replaceOrInsert(.openLinkInNewWindow, in: menu, with: linkItems(for: link))
        }
        if let image = info.imageURL {
            replace(.openImageInNewWindow, in: menu, with: [item("Open Image in New Tab", symbol: "photo.on.rectangle") { open(image, select: true) }])
            insert(after: .copyImage, in: menu, [item("Copy Image Address", symbol: "link") { copy(image) }])
        }
        replace(.openMediaInNewWindow, in: menu, with: [])
        replace(.openFrameInNewWindow, in: menu, with: [])
        if let selection = info.selection {
            let engine = SearchEngine.current
            let query = selection.count > 30 ? selection.prefix(30) + "…" : selection
            // WebKit only offers web search when the click was on the selection.
            replace(.searchWeb, in: menu, with: [item("Search \(engine.title) for “\(query)”", symbol: "magnifyingglass") {
                if let url = engine.searchURL(for: selection) { open(url, select: true) }
            }])
        }
        if info.linkURL == nil, info.imageURL == nil, info.selection == nil, let pageURL = tab.url {
            insert(after: .reload, in: menu, [.separator(), item("Copy Page Link", symbol: "link") { copy(pageURL) }])
        }
        removeDuplicateSeparators(in: menu)
    }

    private func linkItems(for url: URL) -> [NSMenuItem] {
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
        items.append(.separator())
        return items
    }

    // MARK: Actions

    private func open(_ url: URL, select: Bool) {
        store.openTab(url: url, in: store.space(containing: tab), select: select, after: tab)
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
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

    private func item(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> NSMenuItem {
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
