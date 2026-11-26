import WebKit

/// Opens and customises WebKit's Web Inspector for a web view.
/// Uses WebKit's private `_inspector` object (the same one Safari uses); every call is guarded,
/// so a WebKit change degrades to a no-op instead of a crash.
enum WebInspector {
    /// Enables "Inspect Element" in the page context menu.
    static func enableDeveloperExtras(in configuration: WKWebViewConfiguration) {
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
    }

    static var usesChromeStyle: Bool {
        UserDefaults.standard.object(forKey: DefaultsKey.inspectorChromeStyle) as? Bool ?? true
    }

    // MARK: Opening

    static func show(for webView: WKWebView) {
        perform("show", on: webView)
        customize(webView)
    }

    static func showElements(for webView: WKWebView) {
        perform("show", on: webView)
        customize(webView, then: InspectorSkin.showElements)
    }

    static func showConsole(for webView: WKWebView) {
        perform("showConsole", on: webView)
        customize(webView)
    }

    static func showSources(for webView: WKWebView) {
        perform("showResources", on: webView)
        customize(webView)
    }

    static func startElementSelection(for webView: WKWebView) {
        perform("show", on: webView)
        perform("toggleElementSelection", on: webView)
        customize(webView)
    }

    /// Closes a docked inspector, e.g. before its web view is moved out of the window.
    static func close(for webView: WKWebView) { perform("close", on: webView) }

    /// Re-applies (or removes) the DevTools-style look on an inspector that is already open.
    static func refreshStyle(for webView: WKWebView) {
        guard let frontend = frontend(of: webView) else { return }
        restyle(frontend)
    }

    // MARK: Customising the inspector's own page

    /// The inspector's interface is itself a web view; once it exists we restyle it, dock it to the
    /// right the first time (like DevTools), and run `action` when it has finished starting.
    private static func customize(_ webView: WKWebView, then action: String? = nil, attempt: Int = 0) {
        // The inspector page is created asynchronously; give it up to ~6 seconds.
        guard attempt < 60 else { return }
        let retry = { [weak webView] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard let webView else { return }
                customize(webView, then: action, attempt: attempt + 1)
            }
        }
        guard let frontend = frontend(of: webView) else { return retry() }
        adopt(frontend)
        // WebKit sizes the view before adding it to the window, so check again on every pass.
        fillHeight(frontend)

        var actions: [String] = []
        let defaults = UserDefaults.standard
        let needsDocking = !defaults.bool(forKey: DefaultsKey.inspectorDidDockRight)
        if needsDocking { actions.append(InspectorSkin.dockRight) }
        if let action { actions.append(action) }

        let script = InspectorSkin.script(enabled: usesChromeStyle) + " && " + InspectorSkin.whenReady(actions.joined(separator: " "))
        frontend.evaluateJavaScript(script) { result, _ in
            MainActor.assumeIsolated {
                guard result as? Bool == true else { return retry() }
                fillHeight(frontend)
                if needsDocking { defaults.set(true, forKey: DefaultsKey.inspectorDidDockRight) }
            }
        }
    }

    /// Attaches a watcher to the inspector's page (once) that keeps it styled and full-height.
    private static func adopt(_ frontend: WKWebView) {
        guard objc_getAssociatedObject(frontend, &watcherKey) == nil else { return }
        objc_setAssociatedObject(frontend, &watcherKey, InspectorWatcher(frontend: frontend), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static var watcherKey: UInt8 = 0

    /// Our window has no title bar, but WebKit still keeps a side-docked inspector out of the area
    /// where one would be: it makes the view shorter and insets its content, which leaves an empty
    /// strip above the inspector's tabs. Stretch it to the top and drop the inset.
    fileprivate static func fillHeight(_ frontend: WKWebView) {
        guard let container = frontend.superview else { return }
        let bounds = container.bounds
        let frame = frontend.frame
        // Side-docked only: a bottom-docked inspector spans the full width and keeps its own height.
        guard frame.width < bounds.width - 1 else { return }
        if abs(frame.height - bounds.height) > 0.5 || abs(frame.minY - bounds.minY) > 0.5 {
            frontend.frame = NSRect(x: frame.minX, y: bounds.minY, width: frame.width, height: bounds.height)
        }
        if #available(macOS 26.0, *), frontend.obscuredContentInsets.top != 0 {
            var insets = frontend.obscuredContentInsets
            insets.top = 0
            frontend.obscuredContentInsets = insets
        }
    }

    fileprivate static func restyle(_ frontend: WKWebView) {
        frontend.evaluateJavaScript(InspectorSkin.script(enabled: usesChromeStyle))
    }

    private static func frontend(of webView: WKWebView) -> WKWebView? {
        guard let inspector = inspector(of: webView) else { return nil }
        let selector = NSSelectorFromString("inspectorWebView")
        guard inspector.responds(to: selector) else { return nil }
        return inspector.perform(selector)?.takeUnretainedValue() as? WKWebView
    }

    private static func inspector(of webView: WKWebView) -> NSObject? {
        let inspectorKey = NSSelectorFromString("_inspector")
        guard webView.responds(to: inspectorKey) else { return nil }
        return webView.perform(inspectorKey)?.takeUnretainedValue() as? NSObject
    }

    private static func perform(_ selectorName: String, on webView: WKWebView) {
        guard let inspector = inspector(of: webView) else { return }
        let selector = NSSelectorFromString(selectorName)
        if inspector.responds(to: selector) { inspector.perform(selector) }
    }
}

/// Lives as long as one inspector page: restyles it after reloads and re-stretches it when WebKit lays it out.
private final class InspectorWatcher: NSObject {
    private var loading: NSKeyValueObservation?

    init(frontend: WKWebView) {
        super.init()
        loading = frontend.observe(\.isLoading) { frontend, _ in
            MainActor.assumeIsolated { if !frontend.isLoading { WebInspector.restyle(frontend) } }
        }
        frontend.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged(_:)), name: NSView.frameDidChangeNotification, object: frontend)
    }

    @objc private func frameChanged(_ notification: Notification) {
        if let frontend = notification.object as? WKWebView { WebInspector.fillHeight(frontend) }
    }
}
