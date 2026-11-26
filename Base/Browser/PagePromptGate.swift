import Foundation

/// Limits what one page can put in front of the user between two page loads: JavaScript dialogs
/// can be switched off after the first, and other apps can't be launched in a loop.
nonisolated struct PagePromptGate {
    private(set) var dialogCount = 0
    /// The user ticked "Don't allow more dialogs from this page".
    var isSuppressed = false
    private var unpromptedExternalOpens = 0
    private var lastExternalOpen: Date?

    /// Clicks may launch another app at most this often; a script can fake a click.
    static let minimumClickInterval: TimeInterval = 1

    /// Counts a dialog that is about to be shown. Returns true when it should offer to stop further
    /// ones: a page that opens a second dialog may be opening them forever.
    mutating func registerDialog() -> Bool {
        dialogCount += 1
        return dialogCount > 1
    }

    /// Whether the page may hand a link to another app now. Without a click that is allowed once
    /// per page load; with one, not more than once a second.
    mutating func allowsExternalOpen(isUserClick: Bool, now: Date = .now) -> Bool {
        if let lastExternalOpen, now.timeIntervalSince(lastExternalOpen) < Self.minimumClickInterval { return false }
        if !isUserClick {
            guard unpromptedExternalOpens == 0 else { return false }
            unpromptedExternalOpens += 1
        }
        lastExternalOpen = now
        return true
    }

    /// A new page starts with a clean slate.
    mutating func reset() {
        self = PagePromptGate()
    }
}
