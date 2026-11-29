import Foundation
import Observation

/// State of one import from another browser: what to bring over, and how each part went.
@Observable
final class BrowserImportModel {
    enum Status: Equatable {
        case running(Double?)
        case done(String)
        /// The browser simply had none.
        case nothing(String)
        case failed(String, needsFullDiskAccess: Bool)
    }

    var browsers: [DiscoveredBrowser] = []
    var selectedSourceID: CookieSource.ID?
    var targetProfileID: UUID?
    var kinds = Set(ImportKind.allCases)
    /// Cookies only: "github.com, google.com". Empty = all sites.
    var domainFilter = ""
    private(set) var statuses: [ImportKind: Status] = [:]
    private(set) var isRunning = false

    var selectedSource: CookieSource? {
        browsers.lazy.flatMap(\.profiles).first { $0.id == selectedSourceID }
    }

    /// The kinds the chosen browser has.
    var availableKinds: [ImportKind] { ImportKind.available(for: selectedSource) }

    var canImport: Bool {
        selectedSource != nil && targetProfileID != nil && availableKinds.contains(where: kinds.contains) && !isRunning
    }

    /// True once at least one kind of data came over.
    var importedSomething: Bool {
        statuses.values.contains { if case .done = $0 { true } else { false } }
    }

    /// Finds installed browsers (listing files only) and preselects the first profile.
    func load(defaultProfile: UUID) async {
        if targetProfileID == nil { targetProfileID = defaultProfile }
        guard browsers.isEmpty else { return }
        browsers = await Task.detached { BrowserDiscovery().discover() }.value
        if selectedSourceID == nil { selectedSourceID = browsers.first?.profiles.first?.id }
    }

    /// Imports the chosen kinds one after another; a failure in one doesn't stop the others.
    func run(in store: BrowserStore, history: HistoryStore = .shared) async {
        guard let source = selectedSource, let profileID = targetProfileID, !isRunning else { return }
        isRunning = true
        statuses = [:]
        defer { isRunning = false }

        // The pages brought over, for their icons.
        var pages: [URL] = []
        for kind in ImportKind.available(for: source) where kinds.contains(kind) {
            // Icons before cookies: those may wait on a keychain prompt.
            if kind == .cookies {
                await importFavicons(for: pages, from: source, into: store, profileID: profileID)
                pages = []
            }
            statuses[kind] = .running(nil)
            do {
                switch kind {
                case .spaces:
                    let sidebar = try await BrowserImporter.readArcSidebar(source)
                    let summary = store.importArcSidebar(sidebar, into: profileID)
                    pages += Self.tabs(in: store, profileID: profileID).compactMap(Self.address(of:))
                    if !summary.isEmpty {
                        statuses[kind] = .done(Self.described(summary))
                    } else {
                        statuses[kind] = .nothing(sidebar.spaces.isEmpty ? "No spaces found" : "Already imported")
                    }
                case .bookmarks:
                    let tree = try await BrowserImporter.readBookmarks(source)
                    let count = store.bookmarks.importFolder(named: BrowserImporter.folderName(for: source), children: tree)
                    pages += Self.addresses(in: tree)
                    statuses[kind] = count == 0 ? .nothing("No bookmarks found") : .done(Self.counted(count, "bookmark"))
                case .history:
                    let visits = try await BrowserImporter.readHistory(source)
                    await history.importVisits(visits, profileID: profileID)
                    pages += visits.map(\.url)
                    statuses[kind] = visits.isEmpty ? .nothing("No history found") : .done(Self.counted(visits.count, "page"))
                case .cookies:
                    let filter = DomainFilter(domainFilter)
                    let report: (Double) -> Void = { self.statuses[kind] = .running($0) }
                    let summary = try await CookieImporter.run(
                        source, filter: filter, intoChromiumProfile: store.chromiumProfilePath(for: profileID), progress: report
                    )
                    statuses[kind] = summary.imported == 0
                        ? .nothing("No cookies found")
                        : .done("\(Self.counted(summary.imported, "cookie")) from \(Self.counted(summary.domains.count, "site"))")
                }
            } catch let error as CookieImportError {
                statuses[kind] = .failed(error.localizedDescription, needsFullDiskAccess: error == .fullDiskAccessRequired)
            } catch {
                statuses[kind] = .failed(error.localizedDescription, needsFullDiskAccess: false)
            }
        }
        await importFavicons(for: pages, from: source, into: store, profileID: profileID)
    }

    // MARK: Icons

    /// Brings over the browser's icons for the imported pages, so tabs that haven't loaded yet show
    /// theirs. A tab whose site the browser had no icon for asks the site, as a loaded page would.
    /// Nothing to report: a missing icon is the globe there was before.
    private func importFavicons(for pages: [URL], from source: CookieSource, into store: BrowserStore, profileID: UUID) async {
        guard !pages.isEmpty else { return }
        let icons = (try? await BrowserImporter.readFavicons(source, pages: pages)) ?? ImportedFavicons()
        let loader = FaviconLoader.shared
        for (site, data) in icons.sites { loader.addImported(data, forSite: site) }

        var unknown: [String: (page: URL, tabs: [Tab])] = [:]
        for tab in Self.tabs(in: store, profileID: profileID) where tab.favicon == nil {
            guard let url = Self.address(of: tab) else { continue }
            if let data = icons.pages[url.absoluteString], let image = FaviconLoader.thumbnail(from: data) {
                tab.favicon = image
            } else if let image = loader.cached(for: url) {
                tab.favicon = image
            } else if let site = FaviconLoader.key(for: url) {
                unknown[site, default: (url, [])].tabs.append(tab)
            }
        }
        // Not waited for: the rest of the import doesn't hang on slow sites.
        for (page, tabs) in unknown.values {
            Task {
                guard let image = await loader.favicon(forPage: page, iconAddresses: [], isPrivate: false) else { return }
                for tab in tabs where tab.favicon == nil { tab.favicon = image }
            }
        }
    }

    /// Every tab of the profile: in its spaces, and its favorites.
    private static func tabs(in store: BrowserStore, profileID: UUID) -> [Tab] {
        store.spaces.filter { $0.profileID == profileID }.flatMap(\.allTabs) + store.favorites.filter { $0.profileID == profileID }
    }

    /// Where a tab is, or goes when it loads.
    private static func address(of tab: Tab) -> URL? {
        tab.url ?? tab.pinnedPage?.url
    }

    private static func addresses(in bookmarks: [Bookmark]) -> [URL] {
        bookmarks.flatMap { bookmark in [bookmark.url].compactMap(\.self) + addresses(in: bookmark.children) }
    }

    /// "4 spaces, 120 tabs"; "3 tabs" when every space was there already.
    nonisolated static func described(_ summary: ArcImportSummary) -> String {
        let tabs = counted(summary.tabs, "tab")
        return summary.spaces == 0 ? tabs : "\(counted(summary.spaces, "space")), \(tabs)"
    }

    /// "1 page", "20,000 pages".
    nonisolated static func counted(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }
}
