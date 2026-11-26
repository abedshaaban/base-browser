import AppKit
import CryptoKit
import WebKit

/// Finds site icons and keeps them per site, in memory and on disk, so restored tabs have their
/// icon before they are loaded again.
///
/// Icons are fetched by the app rather than by the page, so the request is kept anonymous: its own
/// session with no cookies and no cache, web addresses only, and a size limit. Private windows get
/// their icons the same way but nothing about them is kept.
final class FaviconLoader {
    static let shared = FaviconLoader()

    /// Largest icon file worth downloading.
    nonisolated static let maxBytes = 512 * 1024
    /// Icons are drawn at 16 points; this covers a Retina display with room to spare.
    static let pixelSize = 64

    private var images: [String: NSImage] = [:]
    /// Sites known to have no usable icon, so every page load doesn't ask again.
    private var misses: Set<String> = []
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private let directory: URL?
    private let session: URLSession

    init(directory: URL? = AppPaths.supportDirectory.appending(path: "Favicons", directoryHint: .isDirectory)) {
        self.directory = directory
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
    }

    /// The icon for a page's site if it is already known. Cheap enough for a view body: at most one
    /// small file read per site, the first time it is asked for.
    func cached(for url: URL?) -> NSImage? {
        guard let key = Self.key(for: url) else { return nil }
        if let image = images[key] { return image }
        guard !misses.contains(key), let file = file(for: key), let image = NSImage(contentsOf: file) else { return nil }
        images[key] = image
        return image
    }

    func favicon(for webView: WKWebView, isPrivate: Bool) async -> NSImage? {
        guard let pageURL = webView.url, let key = Self.key(for: pageURL) else { return nil }
        if !isPrivate {
            if let image = cached(for: pageURL) { return image }
            if misses.contains(key) { return nil }
            if let running = inFlight[key] { return await running.value }
        }

        let script = """
        (() => {
          const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
          const best = links.find(l => (l.sizes && l.sizes.value || '').includes('32')) || links[0];
          return best ? best.href : null;
        })()
        """
        let href = try? await webView.evaluateJavaScript(script) as? String
        return await favicon(forPage: pageURL, iconAddresses: [href.flatMap(URL.init(string:))].compactMap(\.self), isPrivate: isPrivate)
    }

    /// The icon for a page, given the icon addresses the page itself named (tried in order, then
    /// the site's /favicon.ico).
    func favicon(forPage pageURL: URL, iconAddresses: [URL], isPrivate: Bool) async -> NSImage? {
        guard let key = Self.key(for: pageURL) else { return nil }
        if !isPrivate {
            if let image = cached(for: pageURL) { return image }
            if misses.contains(key) { return nil }
            if let running = inFlight[key] { return await running.value }
        }
        let candidates = (iconAddresses + [URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL].compactMap(\.self))
            .filter(Self.isFetchable)

        let task = Task { [session] () -> NSImage? in
            for candidate in candidates {
                if let data = await Self.fetch(candidate, using: session), let image = Self.thumbnail(from: data) { return image }
            }
            return nil
        }
        guard !isPrivate else { return await task.value }

        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            images[key] = image
            store(image, for: key)
        } else {
            misses.insert(key)
        }
        return image
    }

    /// Forgets every icon, in memory and on disk.
    func removeAll() {
        images = [:]
        misses = []
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Rules

    /// One icon per site: scheme, host and port, so an http page can't supply the icon shown for https.
    static func key(for url: URL?) -> String? {
        guard let url, isFetchable(url), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return "\(url.scheme?.lowercased() ?? "")://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// A page names its own icon, so the address is untrusted: only the web, never `file:` or `data:`.
    static func isFetchable(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Scales an icon down to a small bitmap once, instead of keeping (and resizing on every draw)
    /// whatever size the site served. Returns nil for data that isn't an image.
    static func thumbnail(from data: Data) -> NSImage? {
        guard data.count <= maxBytes, let source = NSImage(data: data), source.size.width > 0, source.size.height > 0,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: pixelSize, pixelsHigh: pixelSize, bitsPerSample: 8, samplesPerPixel: 4,
                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: pixelSize / 2, height: pixelSize / 2))
        image.addRepresentation(bitmap)
        return image
    }

    // MARK: Private

    /// Downloads at most `maxBytes`; a bigger answer is abandoned rather than buffered.
    nonisolated private static func fetch(_ url: URL, using session: URLSession) async -> Data? {
        guard let (bytes, response) = try? await session.bytes(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard response.expectedContentLength <= Int64(maxBytes) else { return nil }
        var data = Data()
        data.reserveCapacity(max(0, min(Int(response.expectedContentLength), maxBytes)))
        do {
            for try await byte in bytes {
                guard data.count < maxBytes else { return nil }
                data.append(byte)
            }
        } catch {
            return nil
        }
        return data
    }

    private func file(for key: String) -> URL? {
        let name = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory?.appending(path: "\(name).png")
    }

    private func store(_ image: NSImage, for key: String) {
        guard let file = file(for: key), let bitmap = image.representations.first as? NSBitmapImageRep,
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: file, options: .atomic)
        }
    }
}
