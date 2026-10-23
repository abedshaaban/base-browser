import WebKit

/// Opens WebKit's Web Inspector for a web view.
/// Uses WebKit's private `_inspector` object (the same one Safari uses); every call is guarded,
/// so a WebKit change degrades to a no-op instead of a crash.
enum WebInspector {
    /// Enables "Inspect Element" in the page context menu.
    static func enableDeveloperExtras(in configuration: WKWebViewConfiguration) {
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
    }

    static func show(for webView: WKWebView) { perform("show", on: webView) }
    static func showConsole(for webView: WKWebView) { perform("showConsole", on: webView) }
    static func showSources(for webView: WKWebView) { perform("showResources", on: webView) }
    /// Closes a docked inspector, e.g. before its web view is moved out of the window.
    static func close(for webView: WKWebView) { perform("close", on: webView) }

    static func startElementSelection(for webView: WKWebView) {
        perform("show", on: webView)
        perform("toggleElementSelection", on: webView)
    }

    private static func perform(_ selectorName: String, on webView: WKWebView) {
        let inspectorKey = NSSelectorFromString("_inspector")
        guard webView.responds(to: inspectorKey),
              let inspector = webView.perform(inspectorKey)?.takeUnretainedValue() as? NSObject else { return }
        let selector = NSSelectorFromString(selectorName)
        if inspector.responds(to: selector) { inspector.perform(selector) }
    }
}
