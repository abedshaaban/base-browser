import SwiftUI

/// Menu items owned by the command bar feature: Copy URL and History.
struct CommandBarCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Copy URL") { store.copyCurrentURL() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }

        CommandMenu("History") {
            Button("Show History") { store.showHistory() }
                .keyboardShortcut("y")
            Divider()
            Button("Clear History…") { store.confirmClearHistory() }
        }
    }
}
