import AppKit
import Observation

/// Installed Chrome extensions, run by Chromium. Base keeps the list (`Extensions/registry.json`)
/// and the unpacked files (`Extensions/<id>/`); Chromium loads the enabled ones when it starts and
/// runs their background workers, content scripts and pages in every profile with a folder, never
/// in private windows. Chromium only takes extensions in at start, so installing, removing,
/// enabling or disabling one applies after Base restarts.
@Observable
final class ExtensionHost {
    static let shared = ExtensionHost()

    enum Status: Equatable {
        case working(String)
        case success(String)
        case failure(String)
    }

    /// An extension Chromium is running that has a toolbar button.
    struct ActionItem: Identifiable {
        let id: UUID
        let chromiumID: String
        let name: String
        let tooltip: String
        let icon: NSImage?
        /// The pop-up page's address, when the button has one.
        let popupURL: URL?
        let optionsURL: URL?
    }

    private(set) var records: [InstalledExtension] = []
    /// What each installed extension's manifest says. Missing when it can't be read.
    private(set) var manifests: [UUID: ExtensionManifest] = [:]
    /// The extensions Chromium was given when it started, by registry id, with their Chromium IDs.
    private(set) var loaded: [UUID: String] = [:]
    var status: Status?

    /// The folders asked for at launch: when the list made now differs, a restart is pending.
    @ObservationIgnored private var requestedAtLaunch: [String] = []
    @ObservationIgnored private(set) weak var store: BrowserStore?
    @ObservationIgnored private var icons: [UUID: NSImage] = [:]
    @ObservationIgnored private var popup: ExtensionPopup?

    var isInstalling: Bool {
        if case .working = status { return true }
        return false
    }

    // MARK: Launch

    /// Reads the list and tells Chromium which extensions to load. Call before Chromium starts.
    func prepareForLaunch() {
        records = Self.readRegistry()
        for record in records {
            manifests[record.id] = try? ExtensionManifest(folder: ExtensionInstaller.folder(for: record.id))
        }
        requestedAtLaunch = Self.loadList(for: records, in: ExtensionInstaller.directory)
        ChromiumRuntime.setExtensionFolders(requestedAtLaunch, inside: ExtensionInstaller.directory.path)
    }

    /// Notes which extensions Chromium took in. Call once it has started.
    func chromiumDidStart() {
        let folders = Set(ChromiumRuntime.loadedExtensionFolders)
        for record in records {
            let folder = ExtensionInstaller.folder(for: record.id)
            guard let path = ExtensionID.realPath(of: folder), folders.contains(path),
                  let id = ExtensionID.forExtension(in: folder, key: manifests[record.id]?.key) else { continue }
            loaded[record.id] = id
            NSLog("Base: loaded extension \(record.name) \(record.version) as \(id)")
        }
    }

    func attach(_ store: BrowserStore) {
        self.store = store
    }

    /// The folders Chromium should load: enabled extensions whose folder is there, inside `directory`,
    /// as real paths. Chromium splits its list at commas, so a path with one is left out.
    nonisolated static func loadList(for records: [InstalledExtension], in directory: URL) -> [String] {
        guard let root = ExtensionID.realPath(of: directory) else { return [] }
        var folders: [String] = []
        for record in records where record.enabled {
            let folder = directory.appending(path: record.id.uuidString, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            guard let path = ExtensionID.realPath(of: folder), path.hasPrefix(root + "/"), !path.contains(","),
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                  !folders.contains(path) else { continue }
            folders.append(path)
        }
        return folders
    }

    /// True when the extensions Chromium would load now aren't the ones it loaded at launch.
    var needsRestart: Bool {
        Self.loadList(for: records, in: ExtensionInstaller.directory) != requestedAtLaunch
    }

    // MARK: Install / manage

    func install(_ source: ExtensionSource, sourceDescription: String) {
        guard !isInstalling else { return }
        status = .working("Installing…")
        Task {
            let id = UUID()
            let folder = ExtensionInstaller.folder(for: id)
            do {
                try await ExtensionInstaller.stage(source, into: folder)
                let manifest = try ExtensionManifest(folder: folder)
                if let existing = installedRecord(withSameIDAs: manifest, in: folder) {
                    try? FileManager.default.removeItem(at: folder)
                    status = .failure("“\(existing.name)” is already installed.")
                    return
                }
                guard confirmInstall(manifest) else {
                    try? FileManager.default.removeItem(at: folder)
                    status = nil
                    return
                }
                let record = InstalledExtension(
                    id: id, name: manifest.name, version: manifest.version, source: sourceDescription, enabled: true,
                    grantedPermissions: manifest.permissions, grantedMatchPatterns: manifest.siteAccess, installedAt: .now
                )
                manifests[id] = manifest
                records.append(record)
                saveRegistry()
                status = .success("Added \(record.name). It starts when Base restarts.")
            } catch {
                try? FileManager.default.removeItem(at: folder)
                status = .failure(error.localizedDescription)
            }
        }
    }

    /// Two copies of an extension with the same key would get the same ID, and Chromium runs one.
    private func installedRecord(withSameIDAs manifest: ExtensionManifest, in folder: URL) -> InstalledExtension? {
        guard manifest.key != nil, let id = ExtensionID.forExtension(in: folder, key: manifest.key) else { return nil }
        return records.first { record in
            let key = manifests[record.id]?.key
            return key != nil && ExtensionID.forExtension(in: ExtensionInstaller.folder(for: record.id), key: key) == id
        }
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].enabled != enabled else { return }
        records[index].enabled = enabled
        saveRegistry()
    }

    /// Takes it off the list and deletes its files. Chromium keeps running it until Base restarts.
    func uninstall(_ id: UUID) {
        records.removeAll { $0.id == id }
        manifests[id] = nil
        icons[id] = nil
        saveRegistry()
        if popup?.extensionID == id { popup?.close() }
        let folder = ExtensionInstaller.folder(for: id)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Asks before removing, from the toolbar's menus.
    func confirmUninstall(_ id: UUID) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Remove “\(record.name)”?"
        alert.informativeText = "Its files are deleted. It keeps running until Base restarts."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        uninstall(id)
    }

    // MARK: Pages

    /// `chrome-extension://<id>/<path>` for a running extension.
    func address(of path: String?, for id: UUID) -> URL? {
        guard let path, let chromiumID = loaded[id] else { return nil }
        return Self.address(of: path, inExtension: chromiumID)
    }

    /// A page of an extension's own, from a path its manifest gives (`options_page`,
    /// `default_popup`…). Only ever inside the extension: a manifest saying
    /// "https://elsewhere.example" or "file:///etc/passwd" there gets nil, not that address.
    nonisolated static func address(of path: String, inExtension chromiumID: String) -> URL? {
        guard let base = URL(string: "chrome-extension://\(chromiumID)/") else { return nil }
        let relative = String(path.drop { $0 == "/" })
        let encoded = relative.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? relative
        guard let url = (URL(string: relative, relativeTo: base) ?? URL(string: encoded, relativeTo: base))?.absoluteURL,
              url.scheme == "chrome-extension", url.host() == chromiumID else { return nil }
        return url
    }

    func optionsURL(for id: UUID) -> URL? {
        address(of: manifests[id]?.optionsPage, for: id)
    }

    /// Opens the options page in a new tab of `store`'s current space (the main window's when
    /// `store` is private or missing: extensions don't run in private windows).
    func openOptions(for id: UUID, in store: BrowserStore? = nil) {
        guard let url = optionsURL(for: id) else { return }
        let target = store.flatMap { $0.isPrivate ? nil : $0 } ?? self.store
        target?.openTab(url: url)
    }

    // MARK: Toolbar

    /// Running extensions that declare a toolbar button. An extension removed since launch has no files left.
    func actionItems() -> [ActionItem] {
        records.compactMap { record in
            guard let chromiumID = loaded[record.id], let manifest = manifests[record.id], let action = manifest.action else { return nil }
            return ActionItem(
                id: record.id, chromiumID: chromiumID, name: manifest.name, tooltip: action.title ?? manifest.name,
                icon: icon(for: record.id, manifest: manifest), popupURL: address(of: action.popup, for: record.id),
                optionsURL: optionsURL(for: record.id)
            )
        }
    }

    private func icon(for id: UUID, manifest: ExtensionManifest) -> NSImage? {
        if let icon = icons[id] { return icon }
        guard let path = manifest.toolbarIconPath,
              let image = ExtensionManifest.image(at: path, in: ExtensionInstaller.folder(for: id)) else { return nil }
        icons[id] = image
        return image
    }

    /// Opens the button's pop-up under `anchor`, in the profile of `store`'s current space so that it
    /// shares that space's extension storage.
    func showPopup(for item: ActionItem, anchor: NSView, store: BrowserStore) {
        guard let url = item.popupURL, !store.isPrivate else { return }
        popup?.close()
        let space = store.activeSpace
        let popup = ExtensionPopup(extensionID: item.id, url: url, profilePath: store.chromiumProfilePath(for: space.profileID), store: store, space: space)
        popup.onClose = { [weak self, weak popup] in
            if let popup, self?.popup === popup { self?.popup = nil }
        }
        self.popup = popup
        popup.show(relativeTo: anchor)
    }

    // MARK: Permissions UI

    private func confirmInstall(_ manifest: ExtensionManifest) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Add “\(manifest.name)”?"
        var lines: [String] = []
        if !manifest.permissions.isEmpty { lines.append("Permissions: " + Self.summarize(manifest.permissions)) }
        if !manifest.siteAccess.isEmpty { lines.append("Site access: " + Self.summarize(manifest.siteAccess)) }
        if manifest.manifestVersion < 3 { lines.append("This is a Manifest V2 extension, which this version of Chromium may not run.") }
        if lines.isEmpty { lines.append("This extension requests no special permissions.") }
        lines.append("It starts when Base restarts.")
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: "Add Extension")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func summarize(_ items: [String]) -> String {
        items.count > 12 ? items.prefix(12).joined(separator: ", ") + " and \(items.count - 12) more" : items.joined(separator: ", ")
    }

    // MARK: Registry

    nonisolated static func readRegistry(from url: URL = ExtensionInstaller.registryURL) -> [InstalledExtension] {
        // An unreadable list is kept aside, not overwritten: the installed folders still depend on it.
        DataFile.load([InstalledExtension].self, from: url) ?? []
    }

    private func saveRegistry() {
        do {
            DataFile.write(try JSONEncoder().encode(records), to: ExtensionInstaller.registryURL)
        } catch {
            NSLog("Base: failed to save extension registry: \(error)")
        }
    }
}
