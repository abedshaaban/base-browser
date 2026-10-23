import Foundation

/// Presentation state for the command bar, held by `BrowserStore.commandBar`.
struct CommandBarState {
    enum Mode { case newTab, editCurrentURL }

    var isPresented = false
    var mode: Mode = .newTab
}

extension BrowserStore {
    /// ⌘T
    func presentCommandBarForNewTab() {
        commandBar = CommandBarState(isPresented: true, mode: .newTab)
    }

    /// ⌘L
    func presentCommandBarForCurrentURL() {
        commandBar = CommandBarState(isPresented: true, mode: selectedTab == nil ? .newTab : .editCurrentURL)
    }

    func dismissCommandBar() {
        commandBar.isPresented = false
    }
}
