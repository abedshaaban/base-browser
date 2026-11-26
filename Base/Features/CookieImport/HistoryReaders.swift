import Foundation

// Readers for other browsers' history databases (already copied to a temporary file).
// Each returns the most recently visited pages first, at most `limit` of them.

nonisolated enum ChromiumHistoryReader {
    static func read(databaseAt url: URL, limit: Int) throws -> [ImportedVisit] {
        let db = try SQLiteDatabase(url: url)
        var visits: [ImportedVisit] = []
        try db.query("""
            SELECT url, COALESCE(title, '') AS title, visit_count, last_visit_time
            FROM urls WHERE hidden = 0 AND visit_count > 0
            ORDER BY last_visit_time DESC LIMIT \(limit)
            """) { row in
            // Microseconds since 1601, like cookie times.
            guard let url = URL(string: row.text("url")),
                  let date = ChromiumCookieReader.date(fromChromeTime: row.int64("last_visit_time")) else { return }
            visits.append(ImportedVisit(url: url, title: row.text("title"), visitCount: Int(row.int64("visit_count")), lastVisitedAt: date))
        }
        return visits
    }
}

nonisolated enum FirefoxHistoryReader {
    static func read(databaseAt url: URL, limit: Int) throws -> [ImportedVisit] {
        let db = try SQLiteDatabase(url: url)
        var visits: [ImportedVisit] = []
        try db.query("""
            SELECT url, COALESCE(title, '') AS title, visit_count, last_visit_date
            FROM moz_places WHERE visit_count > 0 AND last_visit_date IS NOT NULL AND hidden = 0
            ORDER BY last_visit_date DESC LIMIT \(limit)
            """) { row in
            guard let url = URL(string: row.text("url")) else { return }
            // Microseconds since 1970.
            let date = Date(timeIntervalSince1970: Double(row.int64("last_visit_date")) / 1_000_000)
            visits.append(ImportedVisit(url: url, title: row.text("title"), visitCount: Int(row.int64("visit_count")), lastVisitedAt: date))
        }
        return visits
    }
}

nonisolated enum SafariHistoryReader {
    static func read(databaseAt url: URL, limit: Int) throws -> [ImportedVisit] {
        let db = try SQLiteDatabase(url: url)
        var visits: [ImportedVisit] = []
        try db.query("""
            SELECT i.url AS url, i.visit_count AS visit_count, MAX(v.visit_time) AS last_visit,
                   COALESCE((SELECT title FROM history_visits WHERE history_item = i.id ORDER BY visit_time DESC LIMIT 1), '') AS title
            FROM history_items i JOIN history_visits v ON v.history_item = i.id
            GROUP BY i.id ORDER BY last_visit DESC LIMIT \(limit)
            """) { row in
            guard let url = URL(string: row.text("url")) else { return }
            // Seconds since 2001.
            let date = Date(timeIntervalSinceReferenceDate: row.double("last_visit"))
            visits.append(ImportedVisit(url: url, title: row.text("title"), visitCount: Int(row.int64("visit_count")), lastVisitedAt: date))
        }
        return visits
    }
}
