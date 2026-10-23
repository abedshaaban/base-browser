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

    @MainActor
    static func install(
        _ result: CookieReadResult,
        filter: DomainFilter,
        into dataStore: WKWebsiteDataStore,
        now: Date = .now,
        progress: (Double) -> Void
    ) async -> CookieImportSummary {
        var summary = CookieImportSummary(failed: result.unreadable)
        var perDomain: [String: Int] = [:]
        let store = dataStore.httpCookieStore
        let total = max(result.cookies.count, 1)

        for (index, cookie) in result.cookies.enumerated() {
            if index % 50 == 0 { progress(Double(index) / Double(total)) }
            guard filter.matches(cookie) else { summary.filteredOut += 1; continue }
            guard !cookie.isExpired(at: now) else { summary.expired += 1; continue }
            guard let httpCookie = cookie.httpCookie else { summary.failed += 1; continue }
            await store.setCookie(httpCookie)
            summary.imported += 1
            perDomain[cookie.host, default: 0] += 1
        }
        progress(1)
        summary.domains = perDomain
            .map { (domain: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.domain < $1.domain }
        return summary
    }
}
