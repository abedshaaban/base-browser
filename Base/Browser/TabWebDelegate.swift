import AppKit
import WebKit

/// Bridges WebKit delegate callbacks back to the tab / store.
final class TabWebDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var tab: Tab?

    init(tab: Tab) { self.tab = tab }

    // The `WKNavigation!` parameters below are dictated by WKNavigationDelegate.
    // swiftlint:disable implicitly_unwrapped_optional
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        tab?.navigationStarted()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        (webView as? BrowserWebView)?.contextInfo = PageContextInfo()
        tab?.didCommitNavigation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tab?.didFinishNavigation()
    }

    /// The page never arrived (offline, bad address, certificate problem…): show an error page.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        tab?.navigationFailed(error, currentURL: webView.url)
    }
    // swiftlint:enable implicitly_unwrapped_optional

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        tab?.didCrash()
    }

    /// HTTP sign-in prompts. Certificate checks and everything else keep WebKit's default handling.
    func webView(
        _ webView: WKWebView,
        respondTo challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let passwordMethods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
        guard passwordMethods.contains(challenge.protectionSpace.authenticationMethod) else { return (.performDefaultHandling, nil) }
        guard let credential = WebDialogs.credential(for: challenge) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, credential)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let isClick = navigationAction.navigationType == .linkActivated
        // ⌘-click / middle-click → background tab.
        if isClick, navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2,
           let url = navigationAction.request.url, let tab {
            tab.owner?.openTab(url: url, select: navigationAction.modifierFlags.contains(.shift), after: tab)
            return (.cancel, preferences)
        }
        // mailto:, tel:, app links: hand over to the app that owns them instead of failing to load.
        if navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url,
           case .openExternally(let needsConfirmation) = ExternalURLPolicy.disposition(for: url, isUserClick: isClick) {
            if tab?.prompts.allowsExternalOpen(isUserClick: isClick) != false {
                ExternalURLPolicy.openExternally(url, needsConfirmation: needsConfirmation, from: webView.url?.host())
            }
            return (.cancel, preferences)
        }
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        if navigationAction.targetFrame?.isMainFrame == true { tab?.navigationRequested() }
        return (.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.track(download, isPrivate: tab?.owner?.isPrivate == true)
        closeIfOpenedOnlyToDownload(webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.track(download, isPrivate: tab?.owner?.isPrivate == true)
        closeIfOpenedOnlyToDownload(webView)
    }

    /// WebKit's own "Download…" context menu items report here (a private delegate callback).
    /// Without it those downloads have nowhere to go and silently do nothing.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: WKDownload) {
        DownloadManager.shared.track(download, isPrivate: tab?.owner?.isPrivate == true)
    }

    /// A tab opened just to fetch a file would otherwise be left behind showing a blank page.
    private func closeIfOpenedOnlyToDownload(_ webView: WKWebView) {
        guard let tab, webView.backForwardList.currentItem == nil else { return }
        tab.owner?.close(tab, remember: false)
    }

    // target=_blank / window.open
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let tab, let store = tab.owner else { return nil }
        let newWebView = BrowserWebView(frame: .zero, configuration: configuration)
        // The new tab shows no address until its page arrives: the opener can write into it
        // meanwhile, and must not get to do that under somebody else's address.
        store.adoptTab(webView: newWebView, after: tab)
        return newWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab else { return }
        tab.owner?.close(tab)
    }

    // MARK: JavaScript dialogs

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async {
        _ = await dialog(.alert, message: message, from: frame, in: webView)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        await dialog(.confirm, message: message, from: frame, in: webView).accepted
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let answer = await dialog(.prompt(defaultText: defaultText ?? ""), message: prompt, from: frame, in: webView)
        return answer.accepted ? answer.text : nil
    }

    /// Shows a page's dialog on its own window, so the rest of the app stays reachable.
    /// Dialogs from tabs that aren't showing, or from a page the user silenced, are dismissed unanswered.
    private func dialog(_ kind: WebDialogs.Kind, message: String, from frame: WKFrameInfo, in webView: WKWebView) async -> WebDialogs.Answer {
        guard let tab, !tab.prompts.isSuppressed, tab.owner?.selectedTab?.id ?? tab.id == tab.id else { return .dismissed }
        // An about:blank or data: frame has no host of its own; name the page it sits in.
        let frameHost = frame.securityOrigin.host
        let origin = frameHost.isEmpty ? tab.url?.host() : frameHost
        let answer = await WebDialogs.javaScriptDialog(
            kind, message: message, origin: origin, offersSuppression: tab.prompts.registerDialog(), window: webView.window
        )
        if answer.suppressFurther { tab.prompts.isSuppressed = true }
        return answer
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
}
