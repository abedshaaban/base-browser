import Foundation

/// Page zoom steps, and the zoom each site was left at.
enum PageZoom {
    static let levels: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// The next level above (`direction > 0`) or below `current`; stays put at either end.
    static func step(from current: Double, direction: Int) -> Double {
        let epsilon = 0.001
        if direction > 0 { return levels.first { $0 > current + epsilon } ?? levels[levels.count - 1] }
        return levels.last { $0 < current - epsilon } ?? levels[0]
    }

    static func label(for zoom: Double) -> String { "\(Int((zoom * 100).rounded()))%" }
}

/// Remembers zoom per site, so a site you enlarged stays enlarged in every tab and after relaunch.
final class ZoomStore {
    static let shared = ZoomStore()

    private let defaults: UserDefaults
    private let key = "zoomByHost"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func zoom(for url: URL?) -> Double {
        guard let host = Self.key(for: url) else { return 1 }
        return (defaults.dictionary(forKey: key)?[host] as? Double) ?? 1
    }

    func setZoom(_ zoom: Double, for url: URL?) {
        guard let host = Self.key(for: url) else { return }
        var all = defaults.dictionary(forKey: key) ?? [:]
        // 100% is the default, so it isn't stored.
        if abs(zoom - 1) < 0.001 { all[host] = nil } else { all[host] = zoom }
        defaults.set(all, forKey: key)
    }

    /// Forgets every site's zoom (the list of hosts is a trace of where the user has been).
    func removeAll() {
        defaults.removeObject(forKey: key)
    }

    private static func key(for url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
