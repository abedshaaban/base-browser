import Foundation
import WebKit

nonisolated struct CookieImportSummary: Sendable {
    var imported = 0
    var expired = 0
    var failed = 0
    var filteredOut = 0
    /// Imported cookie counts per domain, most cookies first.
    var domains: [(domain: String, count: Int)] = []
}

nonisolated enum CookieImporter {
    /// Reads and decrypts a source's cookies off the main actor.
    @concurrent
    static func read(_ source: CookieSource) async throws -> CookieReadResult {
        switch source.format {
        case .chromium(let service):
            try TemporaryCopy.withCopy(of: source.cookieFile) { copy in
                try ChromiumCookieReader.read(databaseAt: copy) { try KeychainPassword.read(service: service) }
            }
        case .firefox:
            try TemporaryCopy.withCopy(of: source.cookieFile, FirefoxCookieReader.read(databaseAt:))
        case .safari:
            try SafariBinaryCookies.parse(readSafariFile(source.cookieFile))
        }
    }

    private static func readSafariFile(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoPermission {
            throw CookieImportError.fullDiskAccessRequired
        } catch CocoaError.fileReadNoSuchFile {
            // Without Full Disk Access the container can look empty, so ask for access first.
            throw hasFullDiskAccess(probing: url) ? CookieImportError.databaseNotFound(url.path) : CookieImportError.fullDiskAccessRequired
        } catch let error as NSError where (error.underlyingErrors.first as? POSIXError)?.code == .EPERM {
            throw CookieImportError.fullDiskAccessRequired
        }
    }

    /// Whether the (TCC-protected) Safari container is readable. Opens nothing but a directory listing.
    static func hasFullDiskAccess(probing url: URL) -> Bool {
        let container = URL.homeDirectory.appending(path: "Library/Containers/com.apple.Safari/Data/Library")
        let probe = url.path.hasPrefix(container.path) ? container : url.deletingLastPathComponent()
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: probe.path)
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    /// Imports `source` into `dataStore`, reporting progress in 0...1.
    @MainActor
    static func run(
        _ source: CookieSource,
        filter: DomainFilter,
        into dataStore: WKWebsiteDataStore,
        progress: (Double) -> Void
    ) async throws -> CookieImportSummary {
        let result = try await read(source)
        return await install(result, filter: filter, into: dataStore, progress: progress)
    }

    /// Imports `source` into a Chromium profile (`profilePath` nil for the private one).
    @MainActor
    static func run(
        _ source: CookieSource,
        filter: DomainFilter,
        intoChromiumProfile profilePath: String?,
        progress: (Double) -> Void
    ) async throws -> CookieImportSummary {
        let result = try await read(source)
        return await install(result, filter: filter, intoChromiumProfile: profilePath, progress: progress)
    }

    /// The same cookie in the form Chromium's cookie store takes.
    static func chromiumCookie(_ cookie: ImportedCookie) -> ChromiumCookie {
        let result = ChromiumCookie()
        result.name = cookie.name
        result.value = cookie.value
        // Kept as the other browser had it: the leading dot is what tells a cookie for a whole
        // domain from one for a single host.
        result.domain = cookie.domain
        result.path = cookie.path.isEmpty ? "/" : cookie.path
        result.isSecure = cookie.isSecure
        result.isHTTPOnly = cookie.isHTTPOnly
        result.expires = cookie.expires
        switch cookie.sameSite {
        // Chromium only takes "send everywhere" together with Secure.
        case .none: result.sameSite = cookie.isSecure ? 1 : 0
        case .lax: result.sameSite = 2
        case .strict: result.sameSite = 3
        // Chromium then treats it as Lax. Never widened to "send everywhere" on a guess.
        case .unspecified: result.sameSite = 0
        }
        return result
    }

    @MainActor
    static func install(
        _ result: CookieReadResult,
        filter: DomainFilter,
        into dataStore: WKWebsiteDataStore,
        now: Date = .now,
        progress: (Double) -> Void
    ) async -> CookieImportSummary {
        let store = dataStore.httpCookieStore
        return await install(result, filter: filter, now: now, progress: progress) { cookies in
            var stored = IndexSet()
            for (index, cookie) in cookies.enumerated() {
                guard let httpCookie = cookie.httpCookie else { continue }
                await store.setCookie(httpCookie)
                stored.insert(index)
            }
            return stored
        }
    }

    @MainActor
    static func install(
        _ result: CookieReadResult,
        filter: DomainFilter,
        intoChromiumProfile profilePath: String?,
        now: Date = .now,
        progress: (Double) -> Void
    ) async -> CookieImportSummary {
        await install(result, filter: filter, now: now, progress: progress) { cookies in
            await withCheckedContinuation { done in
                ChromiumRuntime.add(cookies.map(chromiumCookie), profilePath: profilePath) { done.resume(returning: $0) }
            }
        }
    }

    /// Sorts out which cookies are worth importing and hands them to `add` a batch at a time. `add`
    /// returns the positions, in its batch, of the cookies the browser engine stored.
    @MainActor
    static func install(
        _ result: CookieReadResult,
        filter: DomainFilter,
        now: Date = .now,
        progress: (Double) -> Void,
        add: ([ImportedCookie]) async -> IndexSet
    ) async -> CookieImportSummary {
        var summary = CookieImportSummary(failed: result.unreadable)
        var perDomain: [String: Int] = [:]
        var accepted: [ImportedCookie] = []
        let total = max(result.cookies.count, 1)

        for (index, cookie) in result.cookies.enumerated() {
            if index % 50 == 0 { progress(0.5 * Double(index) / Double(total)) }
            guard filter.matches(cookie) else { summary.filteredOut += 1; continue }
            guard !cookie.isExpired(at: now) else { summary.expired += 1; continue }
            accepted.append(cookie)
        }
        // Reading and checking is the first half of the work; storing is the second.
        progress(0.5)
        for start in stride(from: 0, to: accepted.count, by: 500) {
            let batch = Array(accepted[start..<min(start + 500, accepted.count)])
            let stored = await add(batch).filteredIndexSet { batch.indices.contains($0) }
            summary.imported += stored.count
            summary.failed += batch.count - stored.count
            for index in stored { perDomain[batch[index].host, default: 0] += 1 }
            progress(0.5 + 0.5 * Double(start + batch.count) / Double(max(accepted.count, 1)))
        }
        progress(1)
        summary.domains = perDomain
            .map { (domain: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.domain < $1.domain }
        return summary
    }
}
