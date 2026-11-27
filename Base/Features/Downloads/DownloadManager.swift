import AppKit
import Observation

/// Saves downloads into ~/Downloads and tracks their progress for the downloads popover.
@Observable
final class DownloadManager: NSObject, ChromiumDownloadDelegate {
    static let shared = DownloadManager()

    struct Item: Identifiable, Equatable {
        enum State: Equatable {
            case downloading
            case finished
            case failed(String)
            case cancelled
        }

        let id = UUID()
        var filename: String
        var destination: URL
        var sourceHost: String?
        var sourceURL: URL?
        /// Started in a private window; forgotten when that window closes.
        var isPrivate = false
        var progress: Double = 0
        var state: State = .downloading

        var isActive: Bool { state == .downloading }
    }

    private(set) var items: [Item] = []
    /// Bumped to ask the toolbar button to open its popover (a download started, or the menu item was chosen).
    private(set) var revealRequest = 0

    var activeItems: [Item] { items.filter(\.isActive) }

    /// Average progress of the downloads still running, or nil when idle.
    var overallProgress: Double? {
        let active = activeItems
        return active.isEmpty ? nil : active.map(\.progress).reduce(0, +) / Double(active.count)
    }

    // MARK: Actions

    func showDownloads() {
        if items.isEmpty {
            NSWorkspace.shared.open(URL.downloadsDirectory)
        } else {
            revealRequest += 1
        }
    }

    func cancel(_ item: Item) {
        guard let identifier = chromiumDownloads[item.id] else { return }
        ChromiumRuntime.cancelDownload(identifier)
        finish(item.id, state: .cancelled)
    }

    func open(_ item: Item) {
        NSWorkspace.shared.open(item.destination)
    }

    func revealInFinder(_ item: Item) {
        NSWorkspace.shared.activateFileViewerSelecting([item.destination])
    }

    /// Forgets finished, failed and cancelled downloads. Files on disk are left alone.
    func clearInactive() {
        items.removeAll { !$0.isActive }
    }

    /// The private window closed: its downloads leave the list (the files stay where they were saved).
    func forgetPrivateDownloads() {
        for item in items where item.isPrivate && item.isActive { cancel(item) }
        items.removeAll(where: \.isPrivate)
    }

    func cancelAll() {
        activeItems.forEach(cancel)
    }

    nonisolated static let progressStep = 0.01

    /// Marks a file as downloaded from the internet, so macOS checks it (Gatekeeper) and asks
    /// before running it the first time. Leaves an existing mark alone.
    static func quarantine(_ file: URL, source: URL?) {
        var file = file
        if let existing = try? file.resourceValues(forKeys: [.quarantinePropertiesKey]), existing.quarantineProperties != nil { return }
        var properties: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineAgentNameKey as String: "Base",
        ]
        if let source, ["http", "https"].contains(source.scheme?.lowercased() ?? "") {
            properties[kLSQuarantineDataURLKey as String] = source
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        do {
            try file.setResourceValues(values)
        } catch {
            NSLog("Base: couldn't mark a download as quarantined: \(error.localizedDescription)")
        }
    }

    // MARK: Naming

    /// A path in `folder` for `suggestedFilename` that doesn't overwrite an existing file
    /// ("report.pdf" → "report 1.pdf"). The name is reduced to its last component so a hostile
    /// server can't write outside the folder with a name like "../../.zshrc".
    static func uniqueDestination(
        for suggestedFilename: String,
        in folder: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path()) }
    ) -> URL {
        let name = safeFilename(suggestedFilename)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var destination = folder.appending(path: name, directoryHint: .notDirectory)
        var counter = 1
        while exists(destination) {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            destination = folder.appending(path: candidate, directoryHint: .notDirectory)
            counter += 1
        }
        return destination
    }

    /// Longest name a download gets, in bytes. The file system allows 255; this leaves room for the
    /// " 12" that keeps names apart and for the ending the engine adds while a file is incomplete.
    nonisolated static let maxFilenameBytes = 200

    /// A name that is safe to create in a folder, out of whatever a server suggested: the last path
    /// component only, nothing invisible, not hidden, not too long for the file system.
    nonisolated static func safeFilename(_ suggested: String) -> String {
        let last = (suggested.replacing("\\", with: "/") as NSString).lastPathComponent
        // Control characters and line breaks garble Finder and Terminal. The invisible marks that
        // flip text direction can make "exe.pdf" appear where the real name ends in "fdp.exe".
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned]
        let visible = last.unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) }
        // Finder shows ":" as "/"; neither belongs in a name.
        var name = String(String.UnicodeScalarView(visible)).replacing("/", with: "").replacing(":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // No hidden files by surprise.
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "download" }
        guard name.utf8.count > maxFilenameBytes else { return name }

        // Too long: shorten the front part and keep the extension, which decides what opens the file.
        let ext = (name as NSString).pathExtension
        let keepsExtension = !ext.isEmpty && ext.utf8.count <= 20
        var base = keepsExtension ? (name as NSString).deletingPathExtension : name
        let ending = keepsExtension ? "." + ext : ""
        while !base.isEmpty, base.utf8.count + ending.utf8.count > maxFilenameBytes { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "download" : base) + ending
    }

    /// A place in the Downloads folder that no file and no download still running has taken. Two
    /// downloads of the same name started together would otherwise both be given the first name,
    /// since neither file exists yet, and the second would replace the first.
    private func freeDestination(for suggestedFilename: String) -> URL {
        // Compared ignoring case, as the Mac's disks do: "Report.pdf" and "report.pdf" are one file.
        let taken = Set(activeItems.map { $0.destination.standardizedFileURL.path().lowercased() })
        return Self.uniqueDestination(for: suggestedFilename, in: URL.downloadsDirectory) { candidate in
            taken.contains(candidate.standardizedFileURL.path().lowercased()) || FileManager.default.fileExists(atPath: candidate.path())
        }
    }

    // MARK: Chromium downloads

    /// Chromium's number for each download it runs, by item.
    private var chromiumDownloads: [UUID: Int] = [:]

    private func item(forChromiumDownload identifier: Int) -> UUID? {
        chromiumDownloads.first { $0.value == identifier }?.key
    }

    func chromiumDownload(
        _ identifier: Int, pathForFileNamed name: String, from address: String, page: ChromiumPage?, isPrivate: Bool
    ) -> String? {
        let source = URL(string: address)
        let destination = freeDestination(for: name)
        let item = Item(
            filename: destination.lastPathComponent, destination: destination, sourceHost: source?.host(), sourceURL: source,
            isPrivate: isPrivate || (page?.delegate as? ChromiumTabDelegate)?.tab?.owner?.isPrivate == true
        )
        items.insert(item, at: 0)
        chromiumDownloads[item.id] = identifier
        revealRequest += 1
        return destination.path
    }

    func chromiumDownload(_ identifier: Int, didProgress fraction: Double, state: Int) {
        guard let id = item(forChromiumDownload: identifier) else { return }
        switch state {
        case 0:
            update(id) { if $0.isActive, fraction - $0.progress >= Self.progressStep { $0.progress = fraction } }
        case 1:
            update(id) { $0.progress = 1 }
            if let item = items.first(where: { $0.id == id }) { Self.quarantine(item.destination, source: item.sourceURL) }
            finish(id, state: .finished)
        case 2:
            finish(id, state: .cancelled)
        default:
            // A cancel we started arrives as an interruption too; keep it marked as cancelled.
            if items.first(where: { $0.id == id })?.state == .downloading { finish(id, state: .failed("The download was interrupted.")) }
        }
    }

    // MARK: Private

    private func finish(_ id: UUID, state: Item.State) {
        chromiumDownloads[id] = nil
        update(id) { $0.state = state }
    }

    private func update(_ id: UUID, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
