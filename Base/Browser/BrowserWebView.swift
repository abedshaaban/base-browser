import AppKit
import WebKit

/// What was under the pointer when the page's context menu opened.
/// Reported by an injected script just before WebKit shows the menu.
struct PageContextInfo {
    var linkURL: URL?
    var imageURL: URL?
    /// The `<video>` or `<audio>` under the pointer.
    var mediaURL: URL?
    var mediaIsAudio = false
    /// Set when the click was inside an `<iframe>`.
    var frameURL: URL?
    var selection: String?
    /// When the page reported this; nil for the empty value.
    var reportedAt: Date?

    /// Details are only good for the menu that opens right after the click they describe. Anything
    /// older was left behind by an earlier click and could describe a different link.
    func isCurrent(at now: Date = .now) -> Bool {
        guard let reportedAt else { return true }
        return now.timeIntervalSince(reportedAt) < 2
    }
}

/// WKWebView with a browser-style context menu (open in new / background tab, other spaces, etc.).
final class BrowserWebView: WKWebView {
    weak var tab: Tab?
    var contextInfo = PageContextInfo()

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        if let tab, let store = tab.owner {
            PageContextMenu(info: contextInfo.isCurrent() ? contextInfo : PageContextInfo(), tab: tab, store: store).customize(menu)
        }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        contextInfo = PageContextInfo()
    }
}

/// Receives `contextmenu` details from the page (in an isolated content world).
final class ContextMenuBridge: NSObject, WKScriptMessageHandler {
    private static let name = "baseContextMenu"

    private static let script = """
    window.addEventListener('contextmenu', (event) => {
      // Only real clicks: a page can dispatch its own event to plant a link in the menu.
      if (!event.isTrusted) return;
      const element = event.composedPath().find((node) => node instanceof Element);
      const link = element?.closest('a[href]');
      const image = element?.closest('img');
      const media = element?.closest('video, audio');
      window.webkit.messageHandlers.\(name).postMessage({
        link: link ? link.href : null,
        image: image ? (image.currentSrc || image.src) : null,
        media: media ? (media.currentSrc || media.src || null) : null,
        audio: media ? media.tagName === 'AUDIO' : false,
        selection: String(window.getSelection() || '')
      });
    }, true);
    """

    static func install(in configuration: WKWebViewConfiguration) {
        let controller = configuration.userContentController
        controller.add(ContextMenuBridge(), contentWorld: .defaultClient, name: name)
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
        ))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView as? BrowserWebView, let body = message.body as? [String: Any] else { return }
        let selection = (body["selection"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        webView.contextInfo = PageContextInfo(
            linkURL: (body["link"] as? String).flatMap(URL.init(string:)),
            imageURL: (body["image"] as? String).flatMap(URL.init(string:)),
            mediaURL: (body["media"] as? String).flatMap(URL.init(string:)),
            mediaIsAudio: body["audio"] as? Bool ?? false,
            frameURL: message.frameInfo.isMainFrame ? nil : message.frameInfo.request.url,
            selection: selection?.isEmpty == false ? selection : nil,
            reportedAt: .now
        )
    }
}

/// Reports the link under the pointer so the window can show its address (the "status bar").
final class LinkHoverBridge: NSObject, WKScriptMessageHandler {
    private static let name = "baseLinkHover"

    private static let script = """
    (() => {
      let last = null;
      const report = (href) => {
        if (href === last) return;
        last = href;
        window.webkit.messageHandlers.\(name).postMessage(href || '');
      };
      window.addEventListener('mouseover', (event) => {
        if (!event.isTrusted) return;
        const element = event.composedPath().find((node) => node instanceof Element);
        const link = element?.closest('a[href]');
        report(link ? link.href : null);
      }, true);
      document.addEventListener('mouseleave', (event) => { if (event.isTrusted) report(null); }, true);
    })();
    """

    static func install(in configuration: WKWebViewConfiguration) {
        let controller = configuration.userContentController
        controller.add(LinkHoverBridge(), contentWorld: .defaultClient, name: name)
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
        ))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView as? BrowserWebView, let href = message.body as? String else { return }
        webView.tab?.hoveredLink = Self.displayText(for: href)
    }

    /// Hides `javascript:` noise and keeps very long addresses from being laid out in full.
    static func displayText(for href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasPrefix("javascript:") { return nil }
        return trimmed.count > 300 ? String(trimmed.prefix(300)) + "…" : trimmed
    }
}
