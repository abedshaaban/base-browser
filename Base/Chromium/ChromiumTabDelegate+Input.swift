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

    // MARK: Unsent input (see "Unsent input" in Tab)

    func chromiumPage(_ page: ChromiumPage, didPressKey keyCode: Int, command: Bool, inEditableField: Bool) {
        if EditingKey.isEdit(keyCode: keyCode, command: command, inEditableField: inEditableField) { tab?.noteInput() }
    }

    func chromiumPageDidReceiveInput(_ page: ChromiumPage) {
        tab?.noteInput()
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

/// Which keys, pressed in a page, count as the user editing it. The question behind it is "could
/// this have changed what a text field or an editor holds?", and a doubtful key counts: a tab kept
/// awake for nothing costs memory, a tab put to sleep with a draft in it costs the draft.
enum EditingKey {
    /// `keyCode` is Chromium's number for the key (a Windows virtual-key code).
    static func isEdit(keyCode: Int, command: Bool, inEditableField: Bool) -> Bool {
        // A key an input method took is on its way to becoming text, wherever Chromium thinks the keyboard is.
        if keyCode == usedByInputMethod { return true }
        // Outside a field a key scrolls the page or is one of the site's shortcuts.
        guard inEditableField else { return false }
        if passive.contains(keyCode) { return false }
        return !command || !commandsThatLeaveTextAlone.contains(keyCode)
    }

    private static let usedByInputMethod = 0xE5
    /// Keys that move around or do nothing by themselves: Tab, ⇧ ⌃ ⌥, Caps Lock, Esc, Page Up/Down,
    /// End, Home, the arrows, ⌘, and F1–F24.
    private static let passive: Set<Int> = Set([0x09, 0x10, 0x11, 0x12, 0x14, 0x1B, 0x5B, 0x5C, 0x5D] + Array(0x21...0x28) + Array(0x70...0x87))
    /// With ⌘: select all, copy, find (F, G), the address field (L), new window, print, quit, reload,
    /// new tab, close, the digits (tabs, zoom), + and − (zoom), [ and ] (back, forward). Paste, cut,
    /// undo, redo, delete and anything not listed here count as edits.
    private static let commandsThatLeaveTextAlone: Set<Int> = Set(
        "ACFGLNPQRTW0123456789".unicodeScalars.map { Int($0.value) } + [0xBB, 0xBD, 0xDB, 0xDD]
    )
}
