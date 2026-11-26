import SwiftUI
import WebKit

/// Develop menu: Web Inspector, console and cache-bypassing reload for the current tab.
struct DevelopCommands: Commands {
    private let mainStore: BrowserStore
    @FocusedValue(\.browserStore) private var focusedStore
    @AppStorage(DefaultsKey.inspectorChromeStyle) private var chromeStyle = true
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
            // Each engine brings its own tools; the entries (and their shortcuts) are the same where both have them.
            if PageEngine.current == .chromium {
                chromiumItems(store: store, keys: keys)
            } else {
                webKitItems(store: store, keys: keys)
            }
            Divider()
            Button("Reload Ignoring Cache") {
                store.selectedTab?.page?.reloadIgnoringCache()
                store.selectedTab?.webView?.reloadFromOrigin()
            }
                .keyboardShortcut(keys.keyboard(.reloadIgnoringCache))
        }
    }

    @ViewBuilder
    private func webKitItems(store: BrowserStore, keys: ShortcutMap) -> some View {
        Button("Show Web Inspector") { withWebView(in: store, WebInspector.show) }
            .keyboardShortcut(keys.keyboard(.showInspector))
        Button("Inspect Element") { withWebView(in: store, WebInspector.startElementSelection) }
            .keyboardShortcut(keys.keyboard(.inspectElement))
        Button("Show Elements") { withWebView(in: store, WebInspector.showElements) }
            .keyboardShortcut(keys.keyboard(.showElements))
        Button("Show JavaScript Console") { withWebView(in: store, WebInspector.showConsole) }
            .keyboardShortcut(keys.keyboard(.showConsole))
        Button("Show Page Source") { withWebView(in: store, WebInspector.showSources) }
            .keyboardShortcut(keys.keyboard(.showPageSource))
        Divider()
        Toggle("DevTools-Style Inspector", isOn: $chromeStyle)
            .onChange(of: chromeStyle) {
                for tab in store.spaces.flatMap(\.allTabs) {
                    if let webView = tab.webView { WebInspector.refreshStyle(for: webView) }
                }
            }
    }

    /// Chromium's tools are DevTools itself, so there is no look to choose; where they dock is Base's to decide.
    @ViewBuilder
    private func chromiumItems(store: BrowserStore, keys: ShortcutMap) -> some View {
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
        Picker("Dock Developer Tools", selection: $dockSide) {
            Text("To the Right").tag(DevToolsDock.right)
            Text("At the Bottom").tag(DevToolsDock.bottom)
        }
    }

    private func withWebView(in store: BrowserStore, _ action: (WKWebView) -> Void) {
        guard let tab = store.selectedTab else { return }
        action(store.webView(for: tab))
    }
}
