import AppKit

/// Decides what happens to links Chromium can't show itself: `mailto:`, `tel:`, app links
/// such as `zoommtg:` or `slack:`. Those are handed to the app registered for them.
enum ExternalURLPolicy {
    enum Disposition: Equatable {
        /// A normal page load.
        case loadInBrowser
        /// Hand to another app; ask first unless the user plainly asked for it.
        case openExternally(needsConfirmation: Bool)
    }

    /// Schemes Chromium shows in a tab itself.
    static let browserSchemes = ChromiumSafety.pageSchemes

    /// Well-known system handlers that are safe to open straight from a click.
    static let trustedSchemes: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]

    static func disposition(for url: URL, isUserClick: Bool) -> Disposition {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .loadInBrowser }
        if browserSchemes.contains(scheme) { return .loadInBrowser }
        return .openExternally(needsConfirmation: !(isUserClick && trustedSchemes.contains(scheme)))
    }

    /// Opens `url` in its app, confirming first when needed. Does nothing if no app handles it.
    /// The question is a sheet on `window`, and this returns before it is answered.
    static func openExternally(_ url: URL, needsConfirmation: Bool, from pageHost: String?, window: NSWindow) {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            NSLog("Base: no application registered for \(url.scheme ?? "?") links")
            return
        }
        guard needsConfirmation else {
            NSWorkspace.shared.open(url)
            return
        }
        let appName = FileManager.default.displayName(atPath: appURL.path).replacing(".app", with: "")
        // Security: a page can't pile questions up on a window that already shows one.
        guard window.attachedSheet == nil else { return }
        WebDialogs.confirmOpenExternal(appName: appName, pageHost: pageHost, window: window) { if $0 { NSWorkspace.shared.open(url) } }
    }
}
