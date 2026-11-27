import AppKit

/// Chromium, which draws every page, started once before the app's windows exist.
enum PageEngine {
    /// All of Chromium's files: one folder per profile inside, next to Base's own data.
    static var rootDirectory: URL { AppPaths.supportDirectory.appending(path: "Chromium", directoryHint: .isDirectory) }

    /// "Chromium 158.0.8127.89", for Settings.
    static var version: String { "Chromium \(ChromiumRuntime.chromiumVersion)" }

    /// Starts Chromium. The unit tests never do: their tabs simply stay unloaded. When it can't start
    /// (a build without the framework, say) Base has nothing to show pages with, so it says so and quits.
    static func start() {
        guard !AppPaths.isRunningTests else { return }
        // Chromium only takes extensions in as it starts.
        ExtensionHost.shared.prepareForLaunch()
        guard ChromiumRuntime.start(withRootPath: rootDirectory.path) else {
            NSLog("Base: Chromium could not start")
            showStartFailure()
            exit(1)
        }
        ExtensionHost.shared.chromiumDidStart()
        ChromiumRuntime.downloadDelegate = DownloadManager.shared
    }

    private static func showStartFailure() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Base can’t start its page engine"
        alert.informativeText = """
            Chromium, which Base uses to show web pages, didn’t start, so Base has to quit. \
            Your tabs and other data are untouched. Building or installing Base again usually fixes this.
            """
        alert.addButton(withTitle: "Quit")
        alert.runModal()
    }
}
