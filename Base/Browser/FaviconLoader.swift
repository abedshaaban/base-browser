import AppKit
import CryptoKit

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
    /// Sites found to have no usable icon, and when: every page load doesn't ask again, but a site
    /// that failed (offline, say) is asked again after a while.
    private var misses: [String: ContinuousClock.Instant] = [:]
    /// Sites with no icon saved on disk, so view bodies asking for them don't open files each time.
    private var notOnDisk: Set<String> = []
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    /// Bumped by `removeAll`, so a fetch already under way doesn't put its icon back afterwards.
    private var generation = 0

    static let missLifetime = Duration.seconds(60 * 60)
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
        return cached(key: key)
    }

    private func cached(key: String) -> NSImage? {
        if let image = images[key] { return image }
        guard !notOnDisk.contains(key), !isMiss(key) else { return nil }
        guard let file = file(for: key), let image = NSImage(contentsOf: file) else {
            notOnDisk.insert(key)
            return nil
        }
        images[key] = image
        return image
    }

    /// The icon for a page, given the icon addresses the page itself named (tried in order, then
    /// the site's /favicon.ico).
    func favicon(forPage pageURL: URL, iconAddresses: [URL], isPrivate: Bool) async -> NSImage? {
        guard let key = Self.key(for: pageURL) else { return nil }
        if !isPrivate {
            if let image = cached(for: pageURL) { return image }
            if isMiss(key) { return nil }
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
        let started = generation
        let image = await task.value
        // Everything was forgotten meanwhile (Clear History): nothing is kept from before.
        guard generation == started else { return image }
        inFlight[key] = nil
        if let image {
            images[key] = image
            misses[key] = nil
            store(image, for: key)
        } else {
            misses[key] = .now
        }
        return image
    }

    /// A site's icon brought over from another browser (`BrowserImporter.readFavicons`), kept like
    /// one Base found itself. A site Base already has an icon for keeps its own.
    func addImported(_ data: Data, forSite key: String) {
        guard cached(key: key) == nil, inFlight[key] == nil, let image = Self.thumbnail(from: data) else { return }
        images[key] = image
        misses[key] = nil
        notOnDisk.remove(key)
        store(image, for: key)
    }

    /// Forgets every icon, in memory and on disk.
    func removeAll() {
        generation += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
        images = [:]
        misses = [:]
        notOnDisk = []
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func isMiss(_ key: String) -> Bool {
        guard let when = misses[key] else { return false }
        if when.duration(to: .now) < Self.missLifetime { return true }
        misses[key] = nil
        return false
    }

    // MARK: Rules

    /// One icon per site: scheme, host and port, so an http page can't supply the icon shown for https.
    nonisolated static func key(for url: URL?) -> String? {
        guard let url, isFetchable(url), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return "\(url.scheme?.lowercased() ?? "")://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// A page names its own icon, so the address is untrusted: only the web, never `file:` or `data:`.
    nonisolated static func isFetchable(_ url: URL) -> Bool {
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
