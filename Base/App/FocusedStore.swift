import SwiftUI

extension FocusedValues {
    /// The store of the key browser window, so menu commands act on the window in front
    /// (the normal window or the private one).
    @Entry var browserStore: BrowserStore?
}

enum PrivateWindow {
    static let id = "private"

    /// Opens a link in the private window. Set by the main window, which owns the `openWindow` action;
    /// AppKit code such as the page context menu has no other way to reach it.
    static var openLink: ((URL) -> Void)?
}

/// Installs `PrivateWindow.openLink` for as long as the main window exists.
struct PrivateLinkOpener: ViewModifier {
    let privateStore: BrowserStore
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            PrivateWindow.openLink = { url in
                privateStore.openTab(url: url)
                openWindow(id: PrivateWindow.id)
            }
        }
    }
}

/// Root of the private browsing window.
struct PrivateBrowserWindow: View {
    let store: BrowserStore

    var body: some View {
        BrowserWindow()
            .environment(store)
            .focusedSceneValue(\.browserStore, store)
            .preferredColorScheme(.dark)
            .onDisappear { store.endPrivateSession() }
    }
}

/// File → New Private Window.
struct OpenPrivateWindowButton: View {
    let shortcut: KeyboardShortcut?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Private Window") { openWindow(id: PrivateWindow.id) }
            .keyboardShortcut(shortcut)
    }
}

/// Base → Keyboard Shortcuts…: opens Settings on the Shortcuts pane.
struct OpenShortcutSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Keyboard Shortcuts…") {
            SettingsTab.shortcuts.select()
            openSettings()
        }
    }
}
