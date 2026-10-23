import AppKit
import WebKit

/// Finds and caches favicons per host.
final class FaviconLoader {
    static let shared = FaviconLoader()
    private var cache: [String: NSImage] = [:]

    func cached(for url: URL?) -> NSImage? {
        url?.host().flatMap { cache[$0] }
    }

    func favicon(for webView: WKWebView) async -> NSImage? {
        guard let pageURL = webView.url, let host = pageURL.host() else { return nil }
        if let image = cache[host] { return image }

        let script = """
        (() => {
          const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
          const best = links.find(l => (l.sizes && l.sizes.value || '').includes('32')) || links[0];
          return best ? best.href : null;
        })()
        """
        let href = try? await webView.evaluateJavaScript(script) as? String
        let iconURL = href.flatMap(URL.init(string:)) ?? URL(string: "/favicon.ico", relativeTo: pageURL)
        guard let iconURL,
              let (data, _) = try? await URLSession.shared.data(from: iconURL),
              let image = NSImage(data: data) else { return nil }
        cache[host] = image
        return image
    }
}
