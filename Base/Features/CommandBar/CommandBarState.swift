import AppKit
import SwiftUI

/// Presentation state for the command bar, held by `BrowserStore.commandBar`.
struct CommandBarState {
    enum Mode { case newTab, editCurrentURL }

    var isPresented = false
    var mode: Mode = .newTab
    /// Changes on every presentation so the panel starts fresh.
    var presentationID = UUID()
    var isHistoryPresented = false
    var toast: Toast?

    struct Toast: Equatable {
        let id = UUID()
        let message: String
    }
}

extension BrowserStore {
    /// ⌘T
    func presentCommandBarForNewTab() {
        presentCommandBar(mode: .newTab)
    }

    /// ⌘L
    func presentCommandBarForCurrentURL() {
        presentCommandBar(mode: selectedTab == nil ? .newTab : .editCurrentURL)
    }

    func dismissCommandBar() {
        guard commandBar.isPresented else { return }
        commandBar.isPresented = false
        Task { [weak self] in
            guard let webView = self?.selectedTab?.webView, let window = webView.window else { return }
            window.makeFirstResponder(webView)
        }
    }

    func showHistory() {
        dismissCommandBar()
        commandBar.isHistoryPresented = true
    }

    func copyCurrentURL() {
        guard let url = selectedTab?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        showToast("Copied URL")
    }

    func showToast(_ message: String) {
        let toast = CommandBarState.Toast(message: message)
        withAnimation(.easeOut(duration: 0.15)) { commandBar.toast = toast }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, commandBar.toast == toast else { return }
            withAnimation(.easeIn(duration: 0.2)) { commandBar.toast = nil }
        }
    }

    func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear all browsing history?"
        alert.informativeText = "History is removed for every profile. Open tabs, cookies and website data are kept."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        HistoryStore.shared.clearAll()
        showToast("History Cleared")
    }

    private func presentCommandBar(mode: CommandBarState.Mode) {
        commandBar.mode = mode
        commandBar.presentationID = UUID()
        commandBar.isPresented = true
    }
}
