import Foundation
import os

/// Saving and restoring the session (`state.json`).
extension BrowserStore {
    static var defaultStateURL: URL {
        AppPaths.supportDirectory.appending(path: "state.json")
    }

    /// The saved session, or nil for a first launch. A file that can't be used — damaged, empty, or
    /// written by a newer version of Base — is set aside rather than overwritten by the next save.
    static func loadState(from url: URL) -> AppStateRecord? {
        DataFile.load(AppStateRecord.self, from: url) { state in
            state.version <= AppStateRecord.currentVersion && !state.spaces.isEmpty && !state.profiles.isEmpty
        }
    }

    /// Saves soon. Changes arriving close together are written once, a second after the last one,
    /// but never later than `maximumSaveDelay` after the first: a busy session still gets saved.
    func scheduleSave() {
        guard !isPrivate else { return }
        let now = ContinuousClock.now
        let deadline = saveDeadline ?? now + Self.maximumSaveDelay
        saveDeadline = deadline
        saveTask?.cancel()
        let wait = min(Self.saveDelay, deadline - now)
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.autosave()
        }
    }

    static let saveDelay: Duration = .seconds(1)
    static let maximumSaveDelay: Duration = .seconds(5)

    /// Hands the session to the background writer; encoding and disk work stay off the main thread.
    private func autosave() {
        saveDeadline = nil
        sessionWriter.write(snapshot)
    }

    /// Saves and waits for the file to be written. Used when quitting (and by tests).
    func saveNow() {
        guard !isPrivate else { return }
        saveTask?.cancel()
        saveDeadline = nil
        sessionWriter.writeAndWait(snapshot)
    }

    private var snapshot: AppStateRecord {
        AppStateRecord(
            profiles: profiles, spaces: spaces.map(\.record), activeSpaceID: activeSpaceID, recentlyClosed: recentlyClosed,
            favorites: favorites.map { $0.record(in: nil) }
        )
    }

    /// Files saved while every space had a favorites grid of its own get the one grid all spaces now
    /// share: each space's favorites in turn, in the order of the spaces. Each keeps the profile of
    /// the space it was in, so it stays signed in. A page that was a favorite more than once (often
    /// the same site pinned in two spaces) is kept the first time only, and a space that was showing
    /// a copy left out shows the one kept.
    static func gatheringFavorites(_ state: AppStateRecord) -> AppStateRecord {
        guard state.favorites == nil else { return state }
        var state = state
        var favorites: [TabRecord] = []
        var keptForAddress: [URL: UUID] = [:]
        var replacement: [UUID: UUID] = [:]
        for index in state.spaces.indices {
            for var record in state.spaces[index].pinned {
                if let url = record.url {
                    if let kept = keptForAddress[url] {
                        replacement[record.id] = kept
                        continue
                    }
                    keptForAddress[url] = record.id
                }
                record.profileID = state.spaces[index].profileID
                favorites.append(record)
            }
            state.spaces[index].pinned = []
        }
        for index in state.spaces.indices {
            if let id = state.spaces[index].selectedTabID, let kept = replacement[id] { state.spaces[index].selectedTabID = kept }
        }
        state.favorites = favorites
        return state
    }

    /// A tab from the session file, in the profile its record names if that is one of `profiles`,
    /// else in `profileID` (its space's).
    static func makeTab(from record: TabRecord, profileID: UUID, profiles: Set<UUID>) -> Tab {
        let saved = record.profileID.flatMap { profiles.contains($0) ? $0 : nil }
        return Tab(record: record, profileID: saved ?? profileID)
    }

    static func makeSpace(from record: SpaceRecord, profiles: Set<UUID>) -> Space {
        func tab(_ r: TabRecord) -> Tab {
            makeTab(from: r, profileID: record.profileID, profiles: profiles)
        }
        func item(_ r: PinnedItemRecord) -> PinnedItem {
            switch r {
            case .tab(let t):
                return .tab(tab(t))
            case .folder(let f):
                return .folder(PinnedFolder(id: f.id, name: f.name, isCollapsed: f.isCollapsed, children: f.children.map(item)))
            }
        }
        return Space(
            id: record.id, name: record.name, icon: record.icon,
            colorHex: SpaceColor.normalizedHex(record.colorHex) ?? SpacePalette.colors[0],
            tintIntensity: record.tintIntensity ?? SpaceTint.standard,
            appearance: record.appearance.flatMap(SpaceAppearance.init(rawValue:)) ?? .auto,
            grain: record.grain ?? 0, profileID: record.profileID,
            pinnedItems: (record.pinnedItems ?? []).map(item), isPinnedListCollapsed: record.isPinnedListCollapsed ?? false,
            tabs: record.tabs.map(tab), selectedTabID: record.selectedTabID
        )
    }
}

/// Encodes and writes the session on its own queue, in the order it was handed over.
nonisolated final class SessionWriter: Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "base.session", qos: .utility)
    private let hasBackedUp = OSAllocatedUnfairLock(initialState: false)

    init(url: URL) {
        self.url = url
    }

    /// Where the session from the previous run is kept (`state.backup.json`).
    var backupURL: URL {
        url.deletingLastPathComponent().appending(path: "\(url.deletingPathExtension().lastPathComponent).backup.\(url.pathExtension)")
    }

    func write(_ state: AppStateRecord) {
        queue.async { self.perform(state) }
    }

    func writeAndWait(_ state: AppStateRecord) {
        queue.sync { perform(state) }
    }

    private func perform(_ state: AppStateRecord) {
        // Before the first save of a run, keep the session as the last run left it: a way back if
        // this run goes wrong (a bug, or a clean-up that closed more than was wanted).
        let needsBackup = hasBackedUp.withLock { done in
            defer { done = true }
            return !done
        }
        if needsBackup, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: url, to: backupURL)
        }
        do {
            DataFile.write(try JSONEncoder().encode(state), to: url)
        } catch {
            NSLog("Base: couldn't encode the session: \(error.localizedDescription)")
        }
    }
}
