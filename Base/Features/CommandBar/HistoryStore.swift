import Foundation

struct HistoryEntry: Identifiable, Hashable {
    var id: String { url.absoluteString }
    var url: URL
    var title: String
    var lastVisitedAt: Date
    var visitCount: Int
}

/// Browsing history. STUB — implemented by the CommandBar feature.
final class HistoryStore {
    static let shared = HistoryStore()

    func record(url: URL, title: String, profileID: UUID) {}

    func search(_ query: String, limit: Int = 8) -> [HistoryEntry] { [] }
}
