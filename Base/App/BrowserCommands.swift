import SwiftUI

/// The core menus. Feature-specific menus live in their own `Commands` types.
/// ⌘1–9 (tabs) and ⌃1–9 (spaces) are fixed; every other shortcut can be changed in Settings → Shortcuts.
struct BrowserCommands: Commands {
    private let mainStore: BrowserStore
    @FocusedValue(\.browserStore) private var focusedStore
    @AppStorage(DefaultsKey.keyboardShortcuts) private var savedShortcuts = ""

    /// The window in front (normal or private); the main window when none is focused.
    private var currentStore: BrowserStore { focusedStore ?? mainStore }

    init(store: BrowserStore) {
        mainStore = store
    }

    var body: some Commands {
        // Read here, not inside the button actions: focused values are only valid while the menus are built.
        let store = currentStore
        // Shortcuts come from Settings → Shortcuts; the menus rebuild when they change.
        let keys = ShortcutMap(encoded: savedShortcuts)
        CommandGroup(after: .appSettings) {
            OpenShortcutSettingsButton()
            Button("Set Up Base…") { mainStore.isSetupPresented = true }
        }

        CommandGroup(replacing: .newItem) {
            Button("New Tab") { store.presentCommandBarForNewTab() }
                .keyboardShortcut(keys.keyboard(.newTab))
            OpenPrivateWindowButton(shortcut: keys.keyboard(.newPrivateWindow))
            Button("Open Location…") { store.presentCommandBarForCurrentURL() }
                .keyboardShortcut(keys.keyboard(.openLocation))
            Button("Open File…") { store.openFile() }
                .keyboardShortcut(keys.keyboard(.openFile))
            Button("Close Tab") { store.closeSelectedTab() }
                .keyboardShortcut(keys.keyboard(.closeTab))
            Button("Reopen Closed Tab") { store.reopenLastClosedTab() }
                .keyboardShortcut(keys.keyboard(.reopenClosedTab))
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Page As…") { store.savePage() }
                .keyboardShortcut(keys.keyboard(.savePage))
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { store.printPage() }
                .keyboardShortcut(keys.keyboard(.printPage))
        }

        CommandGroup(after: .pasteboard) {
            // Goes to whatever has the keyboard, like Paste. Web pages know the command by one name
            // and text fields by another.
            Button("Paste and Match Style") {
                for action in [Selector(("pasteAndMatchStyle:")), #selector(NSTextView.pasteAsPlainText(_:))]
                where NSApp.sendAction(action, to: nil, from: nil) { break }
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
        }

        CommandGroup(after: .textEditing) {
            Button("Find on Page…") { store.presentFind() }
                .keyboardShortcut(keys.keyboard(.findOnPage))
            Button("Find Next") { store.findNext() }
                .keyboardShortcut(keys.keyboard(.findNext))
            Button("Find Previous") { store.findNext(backwards: true) }
                .keyboardShortcut(keys.keyboard(.findPrevious))
        }

        CommandMenu("Tabs") {
            Button("Pin / Unpin Tab") { if let tab = store.selectedTab { store.togglePin(tab) } }
                .keyboardShortcut(keys.keyboard(.pinTab))
            Button("Next Tab") { store.selectAdjacentTab(offset: 1) }
                .keyboardShortcut(keys.keyboard(.nextTab))
            Button("Previous Tab") { store.selectAdjacentTab(offset: -1) }
                .keyboardShortcut(keys.keyboard(.previousTab))
            Divider()
            ForEach(1..<10) { n in
                Button(n == 9 ? "Last Tab" : "Tab \(n)") { store.selectTab(at: n == 9 ? -1 : n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")))
            }
        }

        CommandMenu("Spaces") {
            Button("New Space…") { store.presentSpaceEditor(.create) }
                .keyboardShortcut(keys.keyboard(.newSpace))
            Button("Next Space") { store.selectAdjacentSpace(offset: 1) }
                .keyboardShortcut(keys.keyboard(.nextSpace))
            Button("Previous Space") { store.selectAdjacentSpace(offset: -1) }
                .keyboardShortcut(keys.keyboard(.previousSpace))
            Divider()
            ForEach(1..<10) { n in
                Button("Space \(n)") { store.selectSpace(at: n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .control)
            }
        }

        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") { store.toggleSidebar() }
                .keyboardShortcut(keys.keyboard(.toggleSidebar))
            Button("Toggle Layout (Sidebar / Top Bar)") {
                store.layoutMode = store.layoutMode == .sidebar ? .topBar : .sidebar
            }
            .keyboardShortcut(keys.keyboard(.toggleLayout))
            Divider()
            Button("Show Downloads") { DownloadManager.shared.showDownloads() }
                .keyboardShortcut(keys.keyboard(.showDownloads))
            Divider()
            Button("Reload Page") { store.selectedTab?.reload() }
                .keyboardShortcut(keys.keyboard(.reload))
            Button("Stop Loading") { store.selectedTab?.stopLoading() }
                .keyboardShortcut(keys.keyboard(.stopLoading))
            Button("Back") { store.selectedTab?.goBack() }
                .keyboardShortcut(keys.keyboard(.back))
            Button("Forward") { store.selectedTab?.goForward() }
                .keyboardShortcut(keys.keyboard(.forward))
            Button("Actual Size") { store.zoom(0) }
                .keyboardShortcut(keys.keyboard(.actualSize))
            Button("Zoom In") { store.zoom(1) }
                .keyboardShortcut(keys.keyboard(.zoomIn))
            Button("Zoom Out") { store.zoom(-1) }
                .keyboardShortcut(keys.keyboard(.zoomOut))
        }
    }
}
