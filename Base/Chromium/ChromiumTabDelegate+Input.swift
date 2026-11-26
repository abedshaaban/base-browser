import AppKit

/// Keys and swipes in a Chromium page that are Base's to act on rather than the page's.
extension ChromiumTabDelegate {
    /// Chromium asks from the middle of its own work, so nothing is done here: the answer is the
    /// work to do once it has finished with the key, or nil to leave the key alone.
    func chromiumPage(_ page: ChromiumPage, handleKey event: NSEvent, beforePage: Bool) -> (() -> Void)? {
        guard event.type == .keyDown else { return nil }
        if beforePage {
            // Plain typing (letters, with or without ⇧) is never a shortcut; this runs for every key a page gets.
            guard !event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]) else { return nil }
            // Tab and window commands work the same on every page: a site that could keep ⌘W or ⌘Q
            // for itself could keep you from leaving it. Everything else (⌘S, ⌘F…) the page may use.
            guard let shortcut = KeyShortcut(event: event), ShortcutMap.current.isReserved(shortcut) else { return nil }
            return { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
        }
        // Esc that the page had no use for closes the find bar, as it does from the find field.
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == KeyShortcut.escapeKeyCode, modifiers.isEmpty, let store = tab?.owner, store.findBar.isPresented {
            return { store.dismissFind() }
        }
        return nil
    }

    /// Whether a swipe has somewhere to go.
    func chromiumPage(_ page: ChromiumPage, canNavigateForward forward: Bool) -> Bool {
        guard let tab else { return false }
        return forward ? tab.canGoForward : tab.canGoBack
    }

    func chromiumPage(_ page: ChromiumPage, navigateForward forward: Bool) {
        if forward { tab?.goForward() } else { tab?.goBack() }
    }
}
