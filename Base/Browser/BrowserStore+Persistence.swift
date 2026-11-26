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
        sessionWriter.write(snapshot(fresh: false))
    }

    /// Saves and waits for the file to be written. Used when quitting (and by tests).
    func saveNow() {
        guard !isPrivate else { return }
        saveTask?.cancel()
        saveDeadline = nil
        sessionWriter.writeAndWait(snapshot(fresh: true))
    }

    /// `fresh: false` lets background tabs that haven't navigated reuse their last saved state.
    private func snapshot(fresh: Bool) -> AppStateRecord {
        let visibleID = selectedTab?.id
        return AppStateRecord(
            profiles: profiles,
            spaces: spaces.map { fresh ? $0.record : $0.recordForAutosave(visibleTabID: visibleID) },
            activeSpaceID: activeSpaceID,
            recentlyClosed: recentlyClosed
        )
    }

    static func makeSpace(from record: SpaceRecord) -> Space {
        func tab(_ r: TabRecord) -> Tab {
            Tab(
                id: r.id, profileID: record.profileID, url: r.url, title: r.title, lastActiveAt: r.lastActiveAt,
                interactionState: r.interactionState, history: r.history
            )
        }
        return Space(
            id: record.id, name: record.name, icon: record.icon, colorHex: record.colorHex, profileID: record.profileID,
            pinnedTabs: record.pinned.map(tab), tabs: record.tabs.map(tab), selectedTabID: record.selectedTabID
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
