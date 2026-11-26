import Foundation

/// Reading and writing the app's own JSON files (session, bookmarks, extension list).
nonisolated enum DataFile {
    /// Decodes `url`, or returns nil when there is nothing usable there.
    ///
    /// A file that exists but can't be decoded (damaged, or written by a newer version) is moved
    /// aside as `name.unreadable-<time>.ext` first. Starting empty is then safe: the next save
    /// creates a new file instead of overwriting the only copy of the user's data.
    static func load<Value: Decodable>(_ type: Value.Type, from url: URL, accept: (Value) -> Bool = { _ in true }) -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            NSLog("Base: couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
            setAside(url)
            return nil
        }
        if let value = try? JSONDecoder().decode(type, from: data), accept(value) { return value }
        NSLog("Base: \(url.lastPathComponent) couldn't be understood; keeping it aside and starting fresh")
        setAside(url)
        return nil
    }

    /// Where an unreadable `url` is kept.
    static func asideURL(for url: URL, at date: Date = .now) -> URL {
        let stamp = Int(date.timeIntervalSince1970)
        let name = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appending(path: "\(name).unreadable-\(stamp).\(url.pathExtension)")
    }

    private static func setAside(_ url: URL) {
        do {
            try FileManager.default.moveItem(at: url, to: asideURL(for: url))
        } catch {
            NSLog("Base: couldn't set \(url.lastPathComponent) aside: \(error.localizedDescription)")
        }
    }

    /// Writes atomically: a crash or full disk leaves the previous file in place.
    static func write(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("Base: couldn't save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
