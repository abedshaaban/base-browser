import AppKit

/// Quits Base and opens it again, for settings that are only read at launch (the page engine).
enum Relaunch {
    private static var isRequested = false

    /// Quits the usual way, so the downloads question is asked, pages are closed and the session is
    /// saved, and opens Base again once this copy has gone.
    static func restart() {
        isRequested = true
        NSApp.terminate(nil)
        // `terminate` only comes back when quitting was cancelled.
        isRequested = false
    }

    /// The last step of quitting. Leaves a small shell behind that waits for this process to end
    /// before it opens the app: Chromium keeps its profile locked until then, and a copy started
    /// too early would find it locked and fall back to WebKit.
    static func openNewInstanceIfRequested() {
        guard isRequested else { return }
        // If this copy still hasn't gone after 30 seconds the shell gives up rather than start a second one.
        let script = """
            i=0; while /bin/kill -0 "$0" 2>/dev/null && [ $i -lt 150 ]; do /bin/sleep 0.2; i=$((i+1)); done
            /bin/kill -0 "$0" 2>/dev/null || exec /usr/bin/open "$@"
            """
        var openArguments = ["-n", Bundle.main.bundlePath]
        // A scratch profile stays a scratch profile across the restart.
        if let directory = AppPaths.overrideDirectory { openArguments += ["--env", "BASE_SUPPORT_DIR=\(directory.path)"] }
        // `open` hands its own environment to the app. A one-off BASE_ENGINE must not come along:
        // the restart is there to apply the engine chosen in Settings.
        var environment = ProcessInfo.processInfo.environment
        environment["BASE_ENGINE"] = nil

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, String(ProcessInfo.processInfo.processIdentifier)] + openArguments
        shell.environment = environment
        do {
            try shell.run()
        } catch {
            NSLog("Base: could not schedule the restart: \(error.localizedDescription)")
        }
    }
}
