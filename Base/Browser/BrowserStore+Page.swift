import AppKit
import UniformTypeIdentifiers

/// Actions on the current page: zoom, print, opening files and links sent by other apps.
extension BrowserStore {
    // MARK: Links from other apps (default browser)

    /// Opens links handed to Base by macOS: clicks in Mail or Slack, `open https://…`, dropped files.
    /// Only web pages and local files are accepted; anything else is ignored.
    @discardableResult
    func open(externalURLs urls: [URL]) -> [Tab] {
        let tabs = urls
            .filter { ["http", "https", "file"].contains($0.scheme?.lowercased() ?? "") }
            .map { openTab(url: $0) }
        if !tabs.isEmpty { dismissCommandBar() }
        return tabs
    }

    /// ⌘O
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html, .pdf, .image, .text, .movie, .audio, Self.singleFilePage]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        open(externalURLs: panel.urls)
    }

    // MARK: Zoom

    /// `direction` > 0 zooms in, < 0 zooms out, 0 resets. The level is remembered for the site.
    func zoom(_ direction: Int) {
        guard let page = selectedTab?.page else { return }
        let zoom = direction == 0 ? 1 : PageZoom.step(from: page.zoomFactor, direction: direction)
        page.zoomFactor = zoom
        // The page being shown, not one the tab is still on its way to.
        if !isPrivate { ZoomStore.shared.setZoom(zoom, for: page.address.flatMap(URL.init(string:)) ?? selectedTab?.url) }
        let symbol = direction == 0 ? "1.magnifyingglass" : direction > 0 ? "plus.magnifyingglass" : "minus.magnifyingglass"
        showToast("Zoom \(PageZoom.label(for: zoom))", symbol: symbol)
    }

    // MARK: Print

    /// ⌘P. The print sheet also offers "Save as PDF".
    func printPage() {
        selectedTab?.page?.printPage()
    }

    // MARK: Save

    /// Save Page As…: the page with its images and styles in one MHTML file (Chrome's "Web Page,
    /// Single File"), or just its HTML. Pages that aren't HTML (a PDF, an image) are downloaded as
    /// the file they are.
    func savePage() {
        guard let tab = selectedTab, let page = tab.page, let window = page.view.window,
              let pageURL = page.address.flatMap(URL.init(string:)) else { return }
        Task {
            let contentType = await withCheckedContinuation { continuation in
                page.fetchContentType { continuation.resume(returning: $0) }
            }
            if let contentType, !["text/html", "application/xhtml+xml"].contains(contentType) {
                // A PDF or an image is saved as the file it is. Wrapping one in a page would only
                // hide it, so a file that is already on this Mac has nothing to save.
                if PageContextMenu.canDownload(pageURL) {
                    page.downloadAddress(pageURL.absoluteString)
                } else {
                    showToast("Couldn’t save this page", symbol: "exclamationmark.triangle.fill")
                }
                return
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [Self.singleFilePage, .html]
            panel.showsContentTypes = true
            panel.nameFieldStringValue = Self.suggestedSaveName(title: tab.title, url: pageURL)
            guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url else { return }
            let data: Data? = if ["mht", "mhtml"].contains(destination.pathExtension.lowercased()) {
                await withCheckedContinuation { continuation in
                    page.fetchSnapshot { continuation.resume(returning: $0) }
                }
            } else {
                await withCheckedContinuation { continuation in
                    page.fetchSource { continuation.resume(returning: $0.map { Data($0.utf8) }) }
                }
            }
            write(data, to: destination, from: pageURL)
        }
    }

    /// MHTML: one file holding a page and everything it shows. macOS knows the type by itself.
    static let singleFilePage = UTType(filenameExtension: "mhtml") ?? .html

    private func write(_ data: Data?, to destination: URL, from pageURL: URL) {
        do {
            guard let data else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: destination, options: .atomic)
            // A saved page is content from the web: opening it should get the same checks as a download.
            DownloadManager.quarantine(destination, source: pageURL)
            showToast("Saved “\(destination.lastPathComponent)”", symbol: "square.and.arrow.down")
        } catch {
            showToast("Couldn’t save this page", symbol: "exclamationmark.triangle.fill")
        }
    }

    /// A file name (without extension) for a saved page: its title, else its host.
    static func suggestedSaveName(title: String, url: URL?) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters))
            .joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        // A leading dot would make the file hidden.
        let name = String(cleaned.drop { $0 == "." }.prefix(100)).trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return url?.host() ?? "Page"
    }

    // MARK: Default browser

    var isDefaultBrowser: Bool {
        guard let probe = URL(string: "https://example.com"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// Asks macOS to make Base the default browser. The system shows its own confirmation.
    func requestDefaultBrowser() async {
        for scheme in ["http", "https"] {
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
        }
    }
}
