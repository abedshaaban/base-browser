import SwiftUI
import WebKit

/// Develop menu: Web Inspector, console and cache-bypassing reload for the current tab.
struct DevelopCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandMenu("Develop") {
            Button("Show Web Inspector") { withWebView(WebInspector.show) }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Show JavaScript Console") { withWebView(WebInspector.showConsole) }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Show Page Source") { withWebView(WebInspector.showSources) }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Button("Inspect Element") { withWebView(WebInspector.startElementSelection) }
            Divider()
            Button("Reload Ignoring Cache") { store.selectedTab?.webView?.reloadFromOrigin() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }

    private func withWebView(_ action: (WKWebView) -> Void) {
        guard let tab = store.selectedTab else { return }
        action(store.webView(for: tab))
    }
}
