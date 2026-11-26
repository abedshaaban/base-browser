import Foundation
import Testing
import WebKit
@testable import Base

/// The retry for cross-site fetches that WebKit refuses because of a cached copy. The page's `fetch`
/// is replaced by a stand-in that fails unless the request skips the cache, which is how the real
/// thing behaves once the cache holds a copy without the permission header.
struct PageCompatibilityTests {
    private static let standIn = """
    window.calls = [];
    window.fetch = function (input, init) {
      const request = new Request(input, init);
      window.calls.push(request.method + ' ' + request.cache);
      if (window.serverRefuses || request.cache !== 'no-store') return Promise.reject(new TypeError('Load failed'));
      return Promise.resolve(new Response('fresh'));
    };
    """

    /// Runs `body` as an async function in a new page at https://example.com: `setup` first, then the fix.
    private func run(_ body: String, setup: String = standIn) async throws -> String? {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://example.com/"))
        for _ in 0..<200 {
            if try await webView.evaluateJavaScript("location.origin + document.readyState") as? String == "https://example.comcomplete" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await webView.evaluateJavaScript(setup + "true")
        _ = try await webView.evaluateJavaScript(PageCompatibility.staleCopyRetry + "true")
        return try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page) as? String
    }

    /// The outcome of one fetch, and every request the stand-in saw.
    private func attempt(_ call: String) -> String {
        """
        const outcome = await \(call).then((r) => r.text(), (e) => 'failed: ' + e.message);
        return outcome + ' | ' + window.calls.join(', ');
        """
    }

    @Test func aRefusedCrossSiteFetchIsRetriedPastTheCache() async throws {
        let result = try await run(attempt("fetch('https://cdn.example.net/photo.jpg', { cache: 'force-cache' })"))
        #expect(result == "fresh | GET force-cache, GET no-store")
    }

    @Test func aRequestObjectIsRetriedToo() async throws {
        let result = try await run(attempt("fetch(new Request('https://cdn.example.net/photo.jpg'))"))
        #expect(result == "fresh | GET default, GET no-store")
    }

    @Test func otherFailuresAreLeftAlone() async throws {
        // The page's own site, anything that isn't a plain read, and requests the page gave up on.
        #expect(try await run(attempt("fetch('/api/boards')")) == "failed: Load failed | GET default")
        #expect(try await run(attempt("fetch('https://cdn.example.net/save', { method: 'POST', body: 'x' })")) == "failed: Load failed | POST default")
        #expect(try await run(attempt("fetch('https://cdn.example.net/ping', { mode: 'no-cors' })")) == "failed: Load failed | GET default")
        #expect(try await run(attempt("fetch('https://cdn.example.net/a', { cache: 'reload' })")) == "failed: Load failed | GET reload")
        #expect(try await run(attempt("fetch('https://cdn.example.net/a', { signal: AbortSignal.abort() })")) == "failed: Load failed | GET default")
    }

    @Test func anAddressThatStaysRefusedIsOnlyRetriedOnce() async throws {
        let result = try await run("""
        window.serverRefuses = true;
        const first = await fetch('https://cdn.example.net/blocked').catch((e) => e.message);
        const second = await fetch('https://cdn.example.net/blocked').catch((e) => e.message);
        return first + ' | ' + second + ' | ' + window.calls.length;
        """)
        // Two requests for the first call, one for the second; the page sees the original error.
        #expect(result == "Load failed | Load failed | 3")
    }

    @Test func fetchStillLooksBuiltIn() async throws {
        // Scripts that check for tampering look at the name, the argument count and for "[native code]".
        let result = try await run(
            """
            const source = Function.prototype.toString.call(fetch);
            return [fetch !== window.builtIn, fetch.name === window.builtIn.name, fetch.length === window.builtIn.length,
                    source.includes('[native code]'), String(fetch).includes('[native code]')].join(' ');
            """,
            setup: "window.builtIn = window.fetch;"
        )
        #expect(result == "true true true true true")
    }
}
