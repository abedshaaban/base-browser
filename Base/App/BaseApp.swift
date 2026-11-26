import SwiftUI

struct BaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: BrowserStore
    @State private var privateStore = BrowserStore(isPrivate: true)

    init() {
        let store = BrowserStore()
        // Extensions are built on WebKit's extension support; Chromium has no counterpart yet.
        if PageEngine.current == .webKit { ExtensionHost.shared.install(into: store) }
        _store = State(initialValue: store)
        AppDelegate.store = store
        Task.detached(priority: .utility) { TemporaryCopy.removeLeftovers() }
    }

    var body: some Scene {
        Window("Base", id: "main") {
            BrowserWindow()
                .environment(store)
                .focusedSceneValue(\.browserStore, store)
                .modifier(PrivateLinkOpener(privateStore: privateStore))
                // Links from other apps always open in the normal window, never the private one.
                .onOpenURL { store.open(externalURLs: [$0]) }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            BrowserCommands(store: store)
            DevelopCommands(store: store)
            CookieImportCommands(store: store)
            ExtensionCommands(store: store)
            CommandBarCommands(store: store)
            BookmarkCommands(store: store)
        }

        Window("Private Browsing", id: PrivateWindow.id) {
            PrivateBrowserWindow(store: privateStore)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1100, height: 760)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)

        Window("Import from Browser", id: CookieImportWindow.id) {
            BrowserImportPane()
                .environment(store)
        }
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var store: BrowserStore?

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.store?.saveNow()
        HistoryStore.shared.flush()
        ChromiumRuntime.shutdown()
        // Last, so a restart (Settings → General) only opens the new copy after Chromium has stopped.
        Relaunch.openNewInstanceIfRequested()
    }

    /// Quitting stops downloads and leaves half-written files behind, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = DownloadManager.shared.activeItems.count
        guard active > 0 else { return closeChromiumPages() }
        let alert = NSAlert()
        alert.messageText = active == 1 ? "A download is still in progress" : "\(active) downloads are still in progress"
        alert.informativeText = "Quitting now cancels \(active == 1 ? "it" : "them")."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Downloading")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        DownloadManager.shared.cancelAll()
        return closeChromiumPages()
    }

    /// Chromium must see every page closed before it can shut down; quitting waits for that.
    /// Pages still being made count too, and the answer always comes (the runtime gives up waiting after a few seconds).
    private func closeChromiumPages() -> NSApplication.TerminateReply {
        guard ChromiumRuntime.isRunning else { return .terminateNow }
        // A page's back/forward list goes with it: the tabs copy theirs first, then the session is saved.
        AppDelegate.store?.keepPageHistoriesForQuit()
        AppDelegate.store?.saveNow()
        // Answered after this returns, also when nothing was left to close.
        ChromiumRuntime.closeAllPagesThen { DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
