import AppKit
import WebKit

/// Decides what happens to links the web engine can't show itself: `mailto:`, `tel:`, app links
/// such as `zoommtg:` or `slack:`. Those are handed to the app registered for them.
enum ExternalURLPolicy {
    enum Disposition: Equatable {
        /// A normal page load.
        case loadInBrowser
        /// Hand to another app; ask first unless the user plainly asked for it.
        case openExternally(needsConfirmation: Bool)
    }

    /// Schemes WebKit (or our extension host) renders in a tab.
    static let browserSchemes: Set<String> = ["http", "https", "file", "about", "data", "blob", "javascript", "webkit-extension"]

    /// Well-known system handlers that are safe to open straight from a click.
    static let trustedSchemes: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]

    static func disposition(for url: URL, isUserClick: Bool) -> Disposition {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .loadInBrowser }
        if browserSchemes.contains(scheme) || WKWebView.handlesURLScheme(scheme) { return .loadInBrowser }
        return .openExternally(needsConfirmation: !(isUserClick && trustedSchemes.contains(scheme)))
    }

    /// Opens `url` in its app, confirming first when needed. Does nothing if no app handles it.
    /// With a `window`, the question is a sheet on it and this returns before it is answered.
    static func openExternally(_ url: URL, needsConfirmation: Bool, from pageHost: String?, window: NSWindow? = nil) {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            NSLog("Base: no application registered for \(url.scheme ?? "?") links")
            return
        }
        guard needsConfirmation else {
            NSWorkspace.shared.open(url)
            return
        }
        let appName = FileManager.default.displayName(atPath: appURL.path).replacing(".app", with: "")
        if let window {
            // Security: a page can't pile questions up on a window that already shows one.
            guard window.attachedSheet == nil else { return }
            WebDialogs.confirmOpenExternal(appName: appName, pageHost: pageHost, window: window) { if $0 { NSWorkspace.shared.open(url) } }
        } else if WebDialogs.confirmOpenExternal(appName: appName, pageHost: pageHost) {
            NSWorkspace.shared.open(url)
        }
    }
}
