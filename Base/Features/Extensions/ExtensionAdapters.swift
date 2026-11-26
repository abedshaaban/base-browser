import AppKit
import Observation
import WebKit

/// Exposes a `Tab` to WebKit's extension machinery. One adapter per tab id, kept stable for identity.
final class ExtensionTabAdapter: NSObject, WKWebExtensionTab {
    let tabID: UUID
    weak var tab: Tab?
    private weak var store: BrowserStore?
    private weak var host: ExtensionHost?
    private var snapshot: (url: URL?, title: String, isLoading: Bool, pinned: Bool)

    init(tab: Tab, store: BrowserStore, host: ExtensionHost) {
        tabID = tab.id
        self.tab = tab
        self.store = store
        self.host = host
        snapshot = (tab.url, tab.title, tab.isLoading, store.space(containing: tab)?.isPinned(tab) ?? false)
        super.init()
        observeProperties()
    }

    // MARK: Change tracking

    /// Re-arms after each change; reports url/title/loading/pinned diffs to the controller.
    private func observeProperties() {
        guard let tab else { return }
        withObservationTracking {
            _ = tab.url
            _ = tab.title
            _ = tab.isLoading
            _ = store?.space(containing: tab)?.pinnedTabs.count
        } onChange: { [weak self] in
            Task { @MainActor in self?.propertiesDidChange() }
        }
    }

    private func propertiesDidChange() {
        guard let tab, let store else { return }
        let pinned = store.space(containing: tab)?.isPinned(tab) ?? false
        var changed: WKWebExtension.TabChangedProperties = []
        if tab.url != snapshot.url { changed.insert(.URL) }
        if tab.title != snapshot.title { changed.insert(.title) }
        if tab.isLoading != snapshot.isLoading { changed.insert(.loading) }
        if pinned != snapshot.pinned { changed.insert(.pinned) }
        snapshot = (tab.url, tab.title, tab.isLoading, pinned)
        if !changed.isEmpty { host?.controller.didChangeTabProperties(changed, for: self) }
        observeProperties()
    }

    // MARK: WKWebExtensionTab

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        guard let tab, let store, store.activeSpace.contains(tab) else { return nil }
        return host?.window
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        guard let tab, let store else { return NSNotFound }
        return store.activeSpace.allTabs.firstIndex { $0.id == tab.id } ?? NSNotFound
    }

    /// Never wakes suspended tabs: WebKit may query every tab, and content scripts are injected on wake anyway.
    func webView(for context: WKWebExtensionContext) -> WKWebView? { tab?.webView }

    func title(for context: WKWebExtensionContext) -> String? { tab?.displayTitle }

    func url(for context: WKWebExtensionContext) -> URL? { tab?.url }

    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(tab?.isLoading ?? false) }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        guard let tab else { return false }
        return store?.selectedTab?.id == tab.id
    }

    func isPinned(for context: WKWebExtensionContext) -> Bool {
        guard let tab, let store else { return false }
        return store.space(containing: tab)?.isPinned(tab) ?? false
    }

    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store, isPinned(for: context) != pinned { store.togglePin(tab) }
        completionHandler(nil)
    }

    func size(for context: WKWebExtensionContext) -> CGSize { tab?.webView?.bounds.size ?? .zero }

    func zoomFactor(for context: WKWebExtensionContext) -> Double { Double(tab?.webView?.pageZoom ?? 1) }

    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        tab?.webView?.pageZoom = zoomFactor
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        // The extension's own pages are fine; otherwise the web only (no `file:`).
        guard ExtensionHost.mayOpen(url) || url.scheme == context.baseURL.scheme && url.host() == context.baseURL.host() else {
            return completionHandler(ExtensionHost.refusal(url))
        }
        if let tab, let store {
            _ = store.webView(for: tab)
            tab.load(url)
        }
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store {
            let webView = store.webView(for: tab)
            if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store { store.webView(for: tab).goBack() }
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store { store.webView(for: tab).goForward() }
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store { store.select(tab) }
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let tab, let store { store.close(tab) }
        completionHandler(nil)
    }

    func takeSnapshot(
        using configuration: WKSnapshotConfiguration,
        for context: WKWebExtensionContext,
        completionHandler: @escaping (NSImage?, Error?) -> Void
    ) {
        guard let webView = tab?.webView else { return completionHandler(nil, nil) }
        webView.takeSnapshot(with: configuration) { image, error in completionHandler(image, error) }
    }

    /// Lets `activeTab` work: clicking an extension's button grants it access to the current page.
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }
}

/// The single browser window as seen by extensions; its tabs are the active space's tabs, in sidebar order.
final class ExtensionWindowAdapter: NSObject, WKWebExtensionWindow {
    private weak var store: BrowserStore?
    private weak var host: ExtensionHost?

    init(store: BrowserStore, host: ExtensionHost) {
        self.store = store
        self.host = host
    }

    private var nsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil && $0.level == .normal }
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let store, let host else { return [] }
        return store.activeSpace.allTabs.map { host.adapter(for: $0) }
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        guard let host, let tab = store?.selectedTab else { return nil }
        return host.adapter(for: tab)
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = nsWindow else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        if window.isZoomed { return .maximized }
        return .normal
    }

    func setWindowState(_ state: WKWebExtension.WindowState, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let window = nsWindow {
            switch state {
            case .minimized: window.miniaturize(nil)
            case .fullscreen: if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            case .maximized: if !window.isZoomed { window.zoom(nil) }
            default:
                if window.isMiniaturized { window.deminiaturize(nil) }
                if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }
        }
        completionHandler(nil)
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }

    func frame(for context: WKWebExtensionContext) -> CGRect { nsWindow?.frame ?? .null }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        (nsWindow?.screen ?? NSScreen.main)?.frame ?? .null
    }

    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        nsWindow?.setFrame(frame, display: true, animate: false)
        completionHandler(nil)
    }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        nsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        completionHandler(nil)
    }
}
