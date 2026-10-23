import AppKit
import Observation
import WebKit

/// Minimal download handling: saves into ~/Downloads with a unique name and reveals in Finder.
@Observable
final class DownloadManager: NSObject, WKDownloadDelegate {
    static let shared = DownloadManager()

    struct Item: Identifiable {
        let id = UUID()
        var filename: String
        var destination: URL?
        var progress: Double = 0
        var isFinished = false
        var failed = false
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private var downloads: [ObjectIdentifier: UUID] = [:]

    func track(_ download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        let folder = URL.downloadsDirectory
        var destination = folder.appending(path: suggestedFilename)
        let base = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path()) {
            destination = folder.appending(path: ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)")
            counter += 1
        }
        let item = Item(filename: destination.lastPathComponent, destination: destination)
        items.insert(item, at: 0)
        downloads[ObjectIdentifier(download)] = item.id
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        update(download) { $0.isFinished = true; $0.progress = 1 }
        if let id = downloads[ObjectIdentifier(download)],
           let url = items.first(where: { $0.id == id })?.destination {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        update(download) { $0.failed = true }
    }

    private func update(_ download: WKDownload, _ change: (inout Item) -> Void) {
        guard let id = downloads[ObjectIdentifier(download)],
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
