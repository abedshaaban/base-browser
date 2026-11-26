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
    var isBookmarksPresented = false
    var toast: Toast?

    /// A brief confirmation shown over the page ("Link Copied", "Zoom 125%").
    struct Toast: Equatable {
        let id = UUID()
        let message: String
        var symbol = "checkmark.circle.fill"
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
            if let page = self?.selectedTab?.page {
                page.focus()
                return
            }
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
        showToast("Link Copied", symbol: "link")
    }

    /// Shows `message` at the bottom of the page for a moment. A newer toast replaces the one on screen.
    func showToast(_ message: String, symbol: String = "checkmark.circle.fill") {
        let toast = CommandBarState.Toast(message: message, symbol: symbol)
        withAnimation(.spring(duration: 0.3, bounce: 0.2)) { commandBar.toast = toast }
        AccessibilityNotification.Announcement(message).post()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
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
        // These are also a record of sites visited.
        FaviconLoader.shared.removeAll()
        ZoomStore.shared.removeAll()
        showToast("History Cleared")
    }

    private func presentCommandBar(mode: CommandBarState.Mode) {
        commandBar.mode = mode
        commandBar.presentationID = UUID()
        commandBar.isPresented = true
    }
}
