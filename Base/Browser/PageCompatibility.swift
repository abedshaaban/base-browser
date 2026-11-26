import WebKit

/// Corrections for places where WebKit's behaviour breaks ordinary sites.
enum PageCompatibility {
    static func install(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(WKUserScript(
            source: staleCopyRetry, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page
        ))
    }

    /// Retries a cross-site `fetch()` once, past the cache, when it fails.
    ///
    /// WebKit keeps one cached copy per address. Storage services such as S3 only say "other sites may
    /// read this" when the request names the site asking, which an image or a stylesheet background
    /// never does. Once a page has shown a picture that way, the cached copy lacks the permission and
    /// every later `fetch()` of the same picture is refused, on every visit. Trello loads its board
    /// backgrounds like that, so they went missing from the second visit on.
    ///
    /// The retry asks the server directly and leaves the cache alone, so the picture itself still comes
    /// from the cache. `fetch` is wrapped in a proxy so it keeps its name and still reads as built-in
    /// code to scripts that check, and an address whose retry also fails isn't tried again on that page.
    static let staleCopyRetry = """
    (() => {
      const nativeFetch = window.fetch;
      if (typeof nativeFetch !== 'function') return;
      const hopeless = new Set();

      const freshRequest = (args) => {
        try {
          if (!navigator.onLine) return null;
          const request = new Request(args[0], args[1]);
          const url = new URL(request.url);
          if (request.method !== 'GET' || request.mode !== 'cors') return null;
          if (!/^https?:$/.test(url.protocol) || url.origin === location.origin) return null;
          if (request.cache === 'no-store' || request.cache === 'reload') return null;
          if (request.signal && request.signal.aborted) return null;
          if (hopeless.has(request.url)) return null;
          return new Request(request, { cache: 'no-store' });
        } catch {
          return null;
        }
      };

      window.fetch = new Proxy(nativeFetch, {
        apply(target, thisArg, args) {
          return Reflect.apply(target, thisArg, args).catch((error) => {
            const again = error instanceof TypeError ? freshRequest(args) : null;
            if (!again) throw error;
            return Reflect.apply(target, thisArg, [again]).catch(() => {
              if (hopeless.size < 500) hopeless.add(again.url);
              throw error;
            });
          });
        },
      });
    })();
    """
}
