import AppKit
import Observation
import WebKit

/// Hosts WebExtensions via a single persistent `WKWebExtensionController` shared by every web view.
/// `install(into:)` is called once at launch, before any web view is created.
@Observable
final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate {
    static let shared = ExtensionHost()

    enum Status: Equatable {
        case working(String)
        case success(String)
        case failure(String)
    }

    struct ActionItem: Identifiable {
        let id: UUID
        let context: WKWebExtensionContext
        let action: WKWebExtension.Action
    }

    private(set) var records: [InstalledExtension] = []
    private(set) var contexts: [UUID: WKWebExtensionContext] = [:]
    /// Fatal load failures (extension not running).
    private(set) var loadErrors: [UUID: String] = [:]
    /// Non-fatal manifest / runtime issues reported by WebKit.
    private(set) var warnings: [UUID: [String]] = [:]
    /// Bumped whenever an action's icon/badge/label changes so the toolbar re-renders.
    private(set) var actionRevision = 0
    var status: Status?

    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored private(set) weak var store: BrowserStore?
    @ObservationIgnored private(set) var window: ExtensionWindowAdapter?
    @ObservationIgnored private var tabAdapters: [UUID: ExtensionTabAdapter] = [:]
    @ObservationIgnored private var lastActiveTabID: UUID?
    @ObservationIgnored private let anchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
    @ObservationIgnored private var pendingAnchorKey: String?
    @ObservationIgnored private var optionsWindows: [UUID: NSWindow] = [:]

    override private init() {
        controller = WKWebExtensionController(configuration: .default())
        super.init()
        controller.delegate = self
    }

    var isInstalling: Bool {
        if case .working = status { return true }
        return false
    }

    func install(into store: BrowserStore) {
        self.store = store
        window = ExtensionWindowAdapter(store: store, host: self)
        let controller = controller
        store.configurationHooks.append { configuration, _ in
            configuration.webExtensionController = controller
        }
        store.tabEventObservers.append { [weak self] event in self?.handle(event) }
        lastActiveTabID = store.selectedTab?.id
        observeSelection()

        NotificationCenter.default.addObserver(
            self, selector: #selector(contextErrorsDidUpdate(_:)), name: WKWebExtensionContext.errorsDidUpdateNotification, object: nil
        )

        records = Self.readRegistry()
        Task {
            for record in records where record.enabled { await load(record) }
            #if DEBUG
            await runDebugLoadIfRequested()
            #endif
        }
    }

    // MARK: Tabs

    func adapter(for tab: Tab) -> ExtensionTabAdapter {
        if let adapter = tabAdapters[tab.id], adapter.tab === tab { return adapter }
        // `install(into:)` runs at launch, before any tab can reach the extension host.
        // swiftlint:disable:next force_unwrapping
        let adapter = ExtensionTabAdapter(tab: tab, store: store!, host: self)
        tabAdapters[tab.id] = adapter
        return adapter
    }

    private func handle(_ event: TabEvent) {
        guard !contexts.isEmpty else {
            // Nothing to tell, but don't hold on to tabs that are gone.
            if case .closed(let tab) = event { tabAdapters[tab.id] = nil }
            return
        }
        switch event {
        case .opened(let tab):
            controller.didOpenTab(adapter(for: tab))
        case .closed(let tab):
            if let adapter = tabAdapters.removeValue(forKey: tab.id) {
                controller.didCloseTab(adapter, windowIsClosing: false)
            }
        case .activated:
            notifyActivation()
        }
    }

    /// Covers both tab selection and space switches (which change the active tab without a tab event).
    private func observeSelection() {
        guard let store else { return }
        withObservationTracking {
            _ = store.selectedTab?.id
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.notifyActivation()
                self?.observeSelection()
            }
        }
    }

    private func notifyActivation() {
        guard let tab = store?.selectedTab, tab.id != lastActiveTabID else { return }
        let previous = lastActiveTabID.flatMap { tabAdapters[$0] }
        lastActiveTabID = tab.id
        guard !contexts.isEmpty else { return }
        controller.didActivateTab(adapter(for: tab), previousActiveTab: previous)
    }

    // MARK: Loading

    private func load(_ record: InstalledExtension) async {
        loadErrors[record.id] = nil
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: ExtensionInstaller.folder(for: record.id))
            let context = WKWebExtensionContext(for: webExtension)
            // Stable identity so storage and origins survive relaunches.
            context.uniqueIdentifier = record.id.uuidString
            // A UUID's hex digits always form a valid host.
            // swiftlint:disable:next force_unwrapping
            context.baseURL = URL(string: "webkit-extension://\(record.id.uuidString.lowercased().replacing("-", with: ""))/")!
            context.isInspectable = true
            context.inspectionName = record.name

            let permissions = webExtension.requestedPermissions.union(webExtension.optionalPermissions)
            for permission in permissions where record.grantedPermissions.contains(permission.rawValue) {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            let patterns = webExtension.allRequestedMatchPatterns.union(webExtension.optionalPermissionMatchPatterns)
            for pattern in patterns where record.grantedMatchPatterns.contains(pattern.string) {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }

            try controller.load(context)
            contexts[record.id] = context
            refreshWarnings(for: context)
            NSLog("Base: loaded extension \(record.name) \(record.version)")
        } catch {
            loadErrors[record.id] = error.localizedDescription
            NSLog("Base: failed to load extension \(record.name): \(error.localizedDescription)")
        }
    }

    private func unload(_ id: UUID) {
        guard let context = contexts.removeValue(forKey: id) else { return }
        try? controller.unload(context)
        warnings[id] = nil
    }

    @objc private func contextErrorsDidUpdate(_ note: Notification) {
        if let context = note.object as? WKWebExtensionContext { refreshWarnings(for: context) }
    }

    private func refreshWarnings(for context: WKWebExtensionContext) {
        guard let id = UUID(uuidString: context.uniqueIdentifier) else { return }
        let messages = (context.webExtension.errors + context.errors).map(\.localizedDescription)
        warnings[id] = messages.isEmpty ? nil : Array(NSOrderedSet(array: messages)) as? [String]
    }

    // MARK: Install / manage

    func install(_ source: ExtensionSource, sourceDescription: String) {
        guard !isInstalling else { return }
        status = .working("Installing…")
        Task {
            let id = UUID()
            let folder = ExtensionInstaller.folder(for: id)
            do {
                try await ExtensionInstaller.stage(source, into: folder)
                let webExtension = try await WKWebExtension(resourceBaseURL: folder)
                guard confirmInstall(webExtension) else {
                    try? FileManager.default.removeItem(at: folder)
                    status = nil
                    return
                }
                let record = InstalledExtension(
                    id: id,
                    name: webExtension.displayName ?? "Untitled Extension",
                    version: webExtension.displayVersion ?? webExtension.version ?? "",
                    source: sourceDescription,
                    enabled: true,
                    grantedPermissions: webExtension.requestedPermissions.map(\.rawValue).sorted(),
                    grantedMatchPatterns: webExtension.allRequestedMatchPatterns.map(\.string).sorted(),
                    installedAt: .now
                )
                records.append(record)
                saveRegistry()
                await load(record)
                status = loadErrors[id].map { .failure("Installed \(record.name), but it failed to load: \($0)") }
                    ?? .success("Installed \(record.name).")
            } catch {
                try? FileManager.default.removeItem(at: folder)
                status = .failure(error.localizedDescription)
            }
        }
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].enabled != enabled else { return }
        records[index].enabled = enabled
        saveRegistry()
        if enabled {
            let record = records[index]
            Task { await load(record) }
        } else {
            unload(id)
        }
    }

    func uninstall(_ id: UUID) {
        let context = contexts[id]
        records.removeAll { $0.id == id }
        loadErrors[id] = nil
        saveRegistry()
        optionsWindows.removeValue(forKey: id)?.close()
        Task {
            let types = WKWebExtensionController.allExtensionDataTypes
            if let context, let data = await controller.dataRecord(ofTypes: types, for: context) {
                await controller.removeData(ofTypes: types, from: [data])
            }
            unload(id)
            try? FileManager.default.removeItem(at: ExtensionInstaller.folder(for: id))
        }
    }

    func openOptions(for id: UUID) {
        guard let context = contexts[id], let url = context.optionsPageURL,
              let configuration = context.webViewConfiguration else { return }
        if let existing = optionsWindows[id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 560), configuration: configuration)
        webView.isInspectable = true
        webView.load(URLRequest(url: url))
        let window = NSWindow(
            contentRect: webView.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "\(context.webExtension.displayName ?? "Extension") Options"
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)
        optionsWindows[id] = window
        // Let the window and its web view go once it is closed.
        NotificationCenter.default.addObserver(self, selector: #selector(optionsWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func optionsWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        optionsWindows = optionsWindows.filter { $0.value !== window }
    }

    // MARK: Toolbar

    /// Enabled extensions that declare a toolbar action, with per-tab state.
    func actionItems(for tab: Tab?) -> [ActionItem] {
        _ = actionRevision
        guard !contexts.isEmpty else { return [] }
        let tabAdapter = tab.map(adapter(for:))
        return records.compactMap { record in
            guard record.enabled, let context = contexts[record.id] else { return nil }
            let manifest = context.webExtension.manifest
            guard manifest["action"] != nil || manifest["browser_action"] != nil || manifest["page_action"] != nil,
                  let action = context.action(for: tabAdapter) else { return nil }
            return ActionItem(id: record.id, context: context, action: action)
        }
    }

    func performAction(_ item: ActionItem, tab: Tab?, anchorKey: String) {
        pendingAnchorKey = anchorKey
        item.context.performAction(for: tab.map(adapter(for:)))
    }

    func registerAnchor(_ view: NSView, key: String) {
        anchors.setObject(view, forKey: key as NSString)
    }

    private func anchorView(for context: WKWebExtensionContext) -> NSView? {
        let keys = [pendingAnchorKey, context.uniqueIdentifier, ExtensionToolbarItems.overflowAnchorKey].compactMap { $0 }
        pendingAnchorKey = nil
        return keys.lazy.compactMap { self.anchors.object(forKey: $0 as NSString) }.first { $0.window != nil }
    }

    // MARK: Permissions UI

    private func confirmInstall(_ webExtension: WKWebExtension) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Add “\(webExtension.displayName ?? "Extension")”?"
        var lines: [String] = []
        let permissions = webExtension.requestedPermissions.map(\.rawValue).sorted()
        if !permissions.isEmpty { lines.append("Permissions: " + permissions.joined(separator: ", ")) }
        let hosts = webExtension.allRequestedMatchPatterns.map(\.string).sorted()
        if !hosts.isEmpty { lines.append("Site access: " + Self.summarize(hosts)) }
        if webExtension.manifestVersion < 3 { lines.append("This is a Manifest V2 extension; some features may not work.") }
        alert.informativeText = lines.isEmpty ? "This extension requests no special permissions." : lines.joined(separator: "\n\n")
        alert.addButton(withTitle: "Add Extension")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func ask(_ context: WKWebExtensionContext, _ what: String, items: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "“\(context.webExtension.displayName ?? "An extension")” would like \(what)"
        alert.informativeText = Self.summarize(items.sorted())
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func summarize(_ items: [String]) -> String {
        items.count > 12 ? items.prefix(12).joined(separator: ", ") + " and \(items.count - 12) more" : items.joined(separator: ", ")
    }

    private func persistGrants(for context: WKWebExtensionContext, permissions: [String] = [], patterns: [String] = []) {
        guard let id = UUID(uuidString: context.uniqueIdentifier),
              let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].grantedPermissions = Array(Set(records[index].grantedPermissions + permissions)).sorted()
        records[index].grantedMatchPatterns = Array(Set(records[index].grantedMatchPatterns + patterns)).sorted()
        saveRegistry()
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        window.map { [$0] } ?? []
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        focusedWindowFor extensionContext: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        window
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void
    ) {
        guard let store else { return completionHandler(nil, nil) }
        let parent = (configuration.parentTab as? ExtensionTabAdapter)?.tab
        let tab: Tab
        if let url = configuration.url, url.scheme == "webkit-extension",
           let webViewConfiguration = extensionContext.webViewConfiguration,
           let anchor = parent ?? store.selectedTab {
            // Extension pages need the context's configuration; regular tabs would cancel the navigation.
            let webView = WKWebView(frame: .zero, configuration: webViewConfiguration)
            store.adoptTab(webView: webView, url: url, after: anchor)
            webView.load(URLRequest(url: url))
            guard let adopted = store.selectedTab else { return completionHandler(nil, nil) }
            tab = adopted
        } else {
            // An extension can open web pages, not files on this Mac or other apps' links.
            if let url = configuration.url, !Self.mayOpen(url) { return completionHandler(nil, Self.refusal(url)) }
            tab = store.openTab(url: configuration.url, select: configuration.shouldBeActive, after: parent)
        }
        if configuration.shouldBePinned { store.togglePin(tab) }
        completionHandler(adapter(for: tab), nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void
    ) {
        // Single-window browser: open the requested tabs in the current space instead.
        guard let store else { return completionHandler(nil, nil) }
        for url in configuration.tabURLs.reversed() where Self.mayOpen(url) { store.openTab(url: url) }
        for case let adapter as ExtensionTabAdapter in configuration.tabs {
            if let tab = adapter.tab { store.select(tab) }
        }
        completionHandler(window, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        if let id = UUID(uuidString: extensionContext.uniqueIdentifier) { openOptions(for: id) }
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        let names = permissions.map(\.rawValue)
        guard ask(extensionContext, "additional permissions:", items: names) else { return completionHandler([], nil) }
        persistGrants(for: extensionContext, permissions: names)
        completionHandler(permissions, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        let hosts = Set(urls.compactMap { $0.host() ?? $0.absoluteString })
        completionHandler(ask(extensionContext, "to access:", items: Array(hosts)) ? urls : [], nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        let patterns = matchPatterns.map(\.string)
        guard ask(extensionContext, "to access these sites:", items: patterns) else { return completionHandler([], nil) }
        persistGrants(for: extensionContext, patterns: patterns)
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) {
        actionRevision &+= 1
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let popover = action.popupPopover else { return completionHandler(nil) }
        if let anchor = anchorView(for: context) {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else if let content = NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView {
            let rect = NSRect(x: content.bounds.maxX - 60, y: content.bounds.maxY - 40, width: 1, height: 1)
            popover.show(relativeTo: rect, of: content, preferredEdge: .minY)
        }
        completionHandler(nil)
    }

    // MARK: Registry

    /// Addresses an extension may send a tab to through `tabs.create` / `tabs.update`.
    static func mayOpen(_ url: URL) -> Bool {
        ["http", "https", "about"].contains(url.scheme?.lowercased() ?? "")
    }

    static func refusal(_ url: URL) -> any Error {
        NSError(domain: "Base.Extensions", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Extensions can't open \(url.scheme ?? "this kind of") addresses.",
        ])
    }

    private static func readRegistry() -> [InstalledExtension] {
        // An unreadable list is kept aside, not overwritten: the installed folders still depend on it.
        DataFile.load([InstalledExtension].self, from: ExtensionInstaller.registryURL) ?? []
    }

    private func saveRegistry() {
        do {
            DataFile.write(try JSONEncoder().encode(records), to: ExtensionInstaller.registryURL)
        } catch {
            NSLog("Base: failed to save extension registry: \(error)")
        }
    }

    // MARK: Debug

    #if DEBUG
    // swiftlint:disable line_length
    /// `BASE_DEBUG_LOAD_EXTENSION=/path/to/unpacked` loads an extension in place (no copy, no registry),
    /// then checks content-script injection on example.com in an offscreen web view and logs the results.
    /// `BASE_DEBUG_STAGE_WEBSTORE=<id or URL>` downloads + unpacks that CRX into a temp folder and tests it the same way.
    private func runDebugLoadIfRequested() async {
        let environment = ProcessInfo.processInfo.environment
        var path = environment["BASE_DEBUG_LOAD_EXTENSION"]
        var staged: URL?
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        if let input = environment["BASE_DEBUG_STAGE_WEBSTORE"], let id = ExtensionInstaller.webStoreID(from: input) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "base-debug-\(UUID().uuidString)")
            do {
                try await ExtensionInstaller.stage(.webStore(id: id), into: folder)
                staged = folder
                path = folder.path
                NSLog("Base[debug]: staged web store extension \(id) at \(folder.path)")
            } catch {
                NSLog("Base[debug]: web store staging failed: \(error.localizedDescription)")
            }
        }
        guard let path, let store else { return }
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: path))
            let context = WKWebExtensionContext(for: webExtension)
            for permission in webExtension.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
            for pattern in webExtension.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            try controller.load(context)
            let action = context.action(for: nil)
            NSLog("Base[debug]: loaded \(webExtension.displayName ?? "?") mv\(webExtension.manifestVersion) loaded=\(context.isLoaded) action=\(action?.label ?? "nil") popup=\(action?.presentsPopup ?? false) icon=\(action?.icon(for: CGSize(width: 16, height: 16)) != nil) errors=\((webExtension.errors + context.errors).map(\.localizedDescription))")

            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: store.makeConfiguration(for: store.activeSpace.profileID))
            webView.load(URLRequest(url: URL(string: "https://example.com")!))
            try await Task.sleep(for: .seconds(4))
            let border = try await webView.evaluateJavaScript("getComputedStyle(document.documentElement).borderTopWidth + ' ' + getComputedStyle(document.documentElement).borderTopColor")
            NSLog("Base[debug]: content script border on example.com = \(String(describing: border))")
        } catch {
            NSLog("Base[debug]: extension load failed: \(error)")
        }
    }
    // swiftlint:enable line_length
    #endif
}
