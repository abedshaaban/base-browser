import SwiftUI

/// Develop menu: Chromium's developer tools, the console and cache-bypassing reload for the current tab.
struct DevelopCommands: Commands {
    private let mainStore: BrowserStore
    @FocusedValue(\.browserStore) private var focusedStore
    @AppStorage(DevToolsDock.sideKey) private var dockSide = DevToolsDock.right
    @AppStorage(DefaultsKey.keyboardShortcuts) private var savedShortcuts = ""

    /// The window in front (normal or private); the main window when none is focused.
    private var currentStore: BrowserStore { focusedStore ?? mainStore }

    init(store: BrowserStore) {
        mainStore = store
    }

    var body: some Commands {
        // Read here, not inside the button actions: focused values are only valid while the menus are built.
        let store = currentStore
        let keys = ShortcutMap(encoded: savedShortcuts)
        CommandMenu("Develop") {
            Button("Show / Hide Developer Tools") { ChromiumDevTools.toggle(in: store) }
                .keyboardShortcut(keys.keyboard(.showInspector))
            Button("Inspect Element") { ChromiumDevTools.pickElement(in: store) }
                .keyboardShortcut(keys.keyboard(.inspectElement))
            Button("Show Elements") { ChromiumDevTools.show(.elements, in: store) }
                .keyboardShortcut(keys.keyboard(.showElements))
            Button("Show JavaScript Console") { ChromiumDevTools.show(.console, in: store) }
                .keyboardShortcut(keys.keyboard(.showConsole))
            Button("Show Page Source") { ChromiumDevTools.show(.sources, in: store) }
                .keyboardShortcut(keys.keyboard(.showPageSource))
            Divider()
            // The tools are DevTools itself, so there is no look to choose; where they dock is Base's to decide.
            Picker("Dock Developer Tools", selection: $dockSide) {
                Text("To the Right").tag(DevToolsDock.right)
                Text("At the Bottom").tag(DevToolsDock.bottom)
            }
            Divider()
            Button("Reload Ignoring Cache") { store.selectedTab?.page?.reloadIgnoringCache() }
                .keyboardShortcut(keys.keyboard(.reloadIgnoringCache))
        }
    }
}
