import Foundation
import Observation
import WebKit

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

    var canImport: Bool {
        selectedSource != nil && targetProfileID != nil && !kinds.isEmpty && !isRunning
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

        for kind in ImportKind.allCases where kinds.contains(kind) {
            statuses[kind] = .running(nil)
            do {
                switch kind {
                case .bookmarks:
                    let tree = try await BrowserImporter.readBookmarks(source)
                    let count = store.bookmarks.importFolder(named: BrowserImporter.folderName(for: source), children: tree)
                    statuses[kind] = count == 0 ? .nothing("No bookmarks found") : .done(Self.counted(count, "bookmark"))
                case .history:
                    let visits = try await BrowserImporter.readHistory(source)
                    await history.importVisits(visits, profileID: profileID)
                    statuses[kind] = visits.isEmpty ? .nothing("No history found") : .done(Self.counted(visits.count, "page"))
                case .cookies:
                    let filter = DomainFilter(domainFilter)
                    let report: (Double) -> Void = { self.statuses[kind] = .running($0) }
                    let summary = switch PageEngine.current {
                    case .webKit:
                        try await CookieImporter.run(source, filter: filter, into: store.dataStore(for: profileID), progress: report)
                    case .chromium:
                        try await CookieImporter.run(
                            source, filter: filter, intoChromiumProfile: store.chromiumProfilePath(for: profileID), progress: report
                        )
                    }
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
    }

    /// "1 page", "20,000 pages".
    nonisolated static func counted(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }
}
