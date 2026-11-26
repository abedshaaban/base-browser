import SwiftUI

/// Second row of the top bar: back / forward / reload, address pill, layout switch.
struct NavigationBar: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let tab = store.selectedTab
        HStack(spacing: 2) {
            ToolbarIconButton(systemImage: "chevron.left", help: "Back", isEnabled: tab?.canGoBack ?? false) {
                tab?.goBack()
            }
            ToolbarIconButton(systemImage: "chevron.right", help: "Forward", isEnabled: tab?.canGoForward ?? false) {
                tab?.goForward()
            }
            if let tab, tab.isLoading {
                ToolbarIconButton(systemImage: "xmark", help: "Stop") { tab.stopLoading() }
            } else {
                ToolbarIconButton(systemImage: "arrow.clockwise", help: "Reload", isEnabled: tab != nil) {
                    tab?.reload()
                }
            }
            AddressPill()
            DownloadsButton()
            ToolbarIconButton(systemImage: "sidebar.left", help: "Switch to Sidebar Layout") {
                store.layoutMode = .sidebar
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
}
