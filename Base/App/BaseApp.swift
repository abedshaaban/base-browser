import SwiftUI

@main
struct BaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: BrowserStore

    init() {
        let store = BrowserStore()
        ExtensionHost.shared.install(into: store)
        _store = State(initialValue: store)
        AppDelegate.store = store
    }

    var body: some Scene {
        Window("Base", id: "main") {
            BrowserWindow()
                .environment(store)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            BrowserCommands(store: store)
            CookieImportCommands(store: store)
            ExtensionCommands(store: store)
            CommandBarCommands(store: store)
        }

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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
