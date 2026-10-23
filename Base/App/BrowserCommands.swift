import SwiftUI

/// Core keyboard shortcuts. Feature-specific menus live in their own `Commands` types.
struct BrowserCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { store.presentCommandBarForNewTab() }
                .keyboardShortcut("t")
            Button("Open Location…") { store.presentCommandBarForCurrentURL() }
                .keyboardShortcut("l")
            Button("Close Tab") { store.closeSelectedTab() }
                .keyboardShortcut("w")
            Button("Reopen Closed Tab") { store.reopenLastClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
        }

        CommandMenu("Tabs") {
            Button("Pin / Unpin Tab") { if let tab = store.selectedTab { store.togglePin(tab) } }
                .keyboardShortcut("d")
            Button("Next Tab") { store.selectAdjacentTab(offset: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Tab") { store.selectAdjacentTab(offset: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            ForEach(1..<10) { n in
                Button(n == 9 ? "Last Tab" : "Tab \(n)") { store.selectTab(at: n == 9 ? -1 : n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")))
            }
        }

        CommandMenu("Spaces") {
            Button("New Space") { store.addSpace(name: "Space \(store.spaces.count + 1)") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Next Space") { store.selectAdjacentSpace(offset: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Previous Space") { store.selectAdjacentSpace(offset: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Divider()
            ForEach(1..<10) { n in
                Button("Space \(n)") { store.selectSpace(at: n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .control)
            }
        }

        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") { withAnimation(.snappy) { store.isSidebarVisible.toggle() } }
                .keyboardShortcut("s")
            Button("Toggle Layout (Sidebar / Top Bar)") {
                store.layoutMode = store.layoutMode == .sidebar ? .topBar : .sidebar
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Reload Page") { store.selectedTab?.reload() }
                .keyboardShortcut("r")
            Button("Back") { store.selectedTab?.goBack() }
                .keyboardShortcut("[")
            Button("Forward") { store.selectedTab?.goForward() }
                .keyboardShortcut("]")
            Button("Actual Size") { store.selectedTab?.webView?.pageZoom = 1 }
                .keyboardShortcut("0")
            Button("Zoom In") { store.selectedTab?.webView?.pageZoom += 0.1 }
                .keyboardShortcut("+")
            Button("Zoom Out") { store.selectedTab?.webView?.pageZoom -= 0.1 }
                .keyboardShortcut("-")
        }
    }
}
