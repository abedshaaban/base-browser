import AppKit

/// An extension's pop-up: its page in a popover under the toolbar button, sized to its content the
/// way Chrome sizes it (25×25 at the least, 800×600 at the most). The page runs in the profile of
/// the space it was opened from, so it sees that space's extension storage.
final class ExtensionPopup: NSObject, NSPopoverDelegate, ChromiumPageDelegate {
    static let minimumSize = NSSize(width: 25, height: 25)
    static let maximumSize = NSSize(width: 800, height: 600)

    let extensionID: UUID
    /// Called once the popover has closed and the page with it.
    var onClose: (() -> Void)?

    private let popover = NSPopover()
    private let page: ChromiumPage
    private let url: URL
    private weak var store: BrowserStore?
    private weak var space: Space?
    private var isClosed = false

    init(extensionID: UUID, url: URL, profilePath: String?, store: BrowserStore, space: Space) {
        self.extensionID = extensionID
        self.url = url
        self.store = store
        self.space = space
        page = ChromiumPage(profilePath: profilePath)
        super.init()
        page.delegate = self
        page.view.frame = NSRect(origin: .zero, size: Self.minimumSize)
        let controller = NSViewController()
        controller.view = page.view
        popover.contentViewController = controller
        popover.contentSize = Self.minimumSize
        popover.behavior = .transient
        popover.delegate = self
        // Chromium lays the page out at the size its content wants and says what that is; the popover follows.
        page.fitContent(minimum: Self.minimumSize, maximum: Self.maximumSize) { [weak self] size in
            MainActor.assumeIsolated { self?.contentWants(size) }
        }
    }

    func show(relativeTo anchor: NSView) {
        // Chromium only lays out a page it can draw, so the popover goes up first, small, and grows.
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        page.loadAddress(url.absoluteString)
        page.focus()
    }

    func close() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            finish()
        }
    }

    private func contentWants(_ size: NSSize) {
        guard !isClosed else { return }
        let width = min(max(size.width, Self.minimumSize.width), Self.maximumSize.width)
        let height = min(max(size.height, Self.minimumSize.height), Self.maximumSize.height)
        popover.contentSize = NSSize(width: ceil(width), height: ceil(height))
    }

    func popoverDidClose(_ notification: Notification) {
        finish()
    }

    /// The popover is gone: so is the page, cleanly (Chromium can't shut down while it is open).
    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        page.delegate = nil
        page.close()
        onClose?()
    }

    // MARK: ChromiumPageDelegate

    func chromiumPage(_ page: ChromiumPage, didChangeAddress address: String) {}
    func chromiumPage(_ page: ChromiumPage, didChangeTitle title: String) {}
    func chromiumPage(_ page: ChromiumPage, didChangeLoading isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {}
    func chromiumPage(_ page: ChromiumPage, didChangeProgress progress: Double) {}
    func chromiumPageDidStartLoad(_ page: ChromiumPage) {}
    func chromiumPage(_ page: ChromiumPage, didFinishLoadWithStatus status: Int) {}
    func chromiumPage(_ page: ChromiumPage, didFailLoadOf address: String, code: Int, text: String) {
        NSLog("Base: an extension pop-up failed to load (\(code) \(text))")
    }
    func chromiumPage(_ page: ChromiumPage, didChangeIconAddresses addresses: [String]) {}
    func chromiumPage(_ page: ChromiumPage, didHoverLink address: String) {}
    func chromiumPageDidStartDownload(_ page: ChromiumPage) {}
    func chromiumPage(_ page: ChromiumPage, didFind count: Int, current: Int) {}
    func chromiumPageDidResetDialogs(_ page: ChromiumPage) {}
    func chromiumPage(_ page: ChromiumPage, canNavigateForward forward: Bool) -> Bool { false }
    func chromiumPage(_ page: ChromiumPage, navigateForward forward: Bool) {}

    /// Links and `window.open` open as ordinary tabs, in the space the pop-up belongs to. The pop-up
    /// closes once the new page has arrived, as Chrome's does when its tab takes over: Chromium makes
    /// that page from the pop-up's, which has to stay until then.
    func chromiumPage(_ page: ChromiumPage, pageForNewTabWithAddress address: String, inBackground: Bool) -> ChromiumPage? {
        guard let store, !isClosed else { return nil }
        let target = store.openChromiumTab(after: space.flatMap(store.selectedTab(in:)), in: space, select: !inBackground)
        closeWhenLive(target, attempts: 50)
        return target
    }

    private func closeWhenLive(_ target: ChromiumPage, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak target] in
            guard let self, !self.isClosed else { return }
            if target?.isLive != false || attempts <= 0 {
                self.close()
            } else if let target {
                self.closeWhenLive(target, attempts: attempts - 1)
            }
        }
    }

    func chromiumPage(_ page: ChromiumPage, shouldNavigateTo address: String, userGesture: Bool) -> Bool {
        // The pop-up may go to its own pages and to the web; not to Chromium's insides or other apps.
        ChromiumSafety.navigation(to: address) == .load
    }

    func chromiumPageDidRequestClose(_ page: ChromiumPage) {
        // window.close(), as extensions do once their pop-up has done its job.
        close()
    }

    func chromiumPageDidCrash(_ page: ChromiumPage) {
        close()
    }

    func chromiumPage(_ page: ChromiumPage, showContextMenuFor info: ChromiumContextInfo) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let edits: [(String, String, Bool)] = [
            ("Cut", "cut", info.canCut), ("Copy", "copy", info.canCopy), ("Paste", "paste", info.canPaste),
            ("Select All", "selectAll", info.canSelectAll),
        ]
        for (title, command, isEnabled) in edits where isEnabled {
            let target = MenuAction { [weak page] in page?.performEdit(command) }
            let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        guard !menu.items.isEmpty, page.view.window != nil else { return }
        menu.popUp(positioning: nil, at: info.location, in: page.view)
    }

    // The parameters are the bridge protocol's.
    // swiftlint:disable function_parameter_count
    /// A pop-up has nowhere to put a dialog: it is answered as if dismissed.
    func chromiumPage(
        _ page: ChromiumPage, showDialogOfKind kind: Int, message: String, defaultText: String, origin: String,
        completion: @escaping (Bool, String?) -> Void
    ) {
        completion(false, nil)
    }
    // swiftlint:enable function_parameter_count

    func chromiumPage(_ page: ChromiumPage, confirmLeaving completion: @escaping (Bool) -> Void) {
        completion(true)
    }

    func chromiumPage(_ page: ChromiumPage, needsCredentialsFor request: ChromiumSignInRequest, completion: @escaping (String?, String?) -> Void) {
        completion(nil, nil)
    }

    /// The camera, microphone, location and clipboard are for sites in tabs, where the question can name them.
    func chromiumPage(_ page: ChromiumPage, origin: String, wantsPermissions permissions: [String], completion: @escaping (Bool) -> Void) {
        completion(false)
    }

    func chromiumPage(_ page: ChromiumPage, didChangeFullscreen isFullscreen: Bool) {
        if isFullscreen { page.exitFullscreen() }
    }

    /// Tab and window commands (⌘W, ⌘Q…) reach the menus first, as from any page. Esc the page had
    /// no use for closes the pop-up. Other keys go on to the menus once the page has passed on them.
    func chromiumPage(_ page: ChromiumPage, handleKey event: NSEvent, beforePage: Bool) -> (() -> Void)? {
        guard event.type == .keyDown else { return nil }
        if beforePage {
            guard !event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]),
                  let shortcut = KeyShortcut(event: event), ShortcutMap.current.isReserved(shortcut) else { return nil }
            return { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
        }
        guard event.keyCode == KeyShortcut.escapeKeyCode,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        return { [weak self] in self?.close() }
    }
}
