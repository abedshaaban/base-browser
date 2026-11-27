import AppKit

enum BrowserID: String, Codable {
    case base
    case chrome
}

/// A browser the benchmark starts itself, on a profile of its own.
struct Browser {
    let id: BrowserID
    let name: String
    let app: URL
    let version: String

    static func base(at app: URL) throws -> Browser {
        guard FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Base").path) else {
            throw BenchError("No Base to measure at \(app.path).\nBuild the optimised one with 'make release', or point at another with --base-app.")
        }
        let version = infoValue("CFBundleShortVersionString", in: app) ?? "?"
        let build = infoValue("CFBundleVersion", in: app).map { " (build \($0))" } ?? ""
        return Browser(id: .base, name: "Base", app: app, version: version + build)
    }

    static func chrome(at app: URL) throws -> Browser {
        guard FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Google Chrome").path) else {
            throw BenchError("Google Chrome isn't at \(app.path).\nInstall it from https://www.google.com/chrome/, point at it with --chrome-app, or measure Base alone with --only base.")
        }
        return Browser(id: .chrome, name: "Chrome", app: app, version: infoValue("CFBundleShortVersionString", in: app) ?? "?")
    }
}

/// One running copy of a browser that the benchmark started.
final class Session {
    let browser: Browser
    let application: NSRunningApplication
    let pid: pid_t
    let profile: URL
    /// The moment just before macOS was asked to start it.
    let asked: Double
    /// The window size Chrome was asked for (Base opens at the size its window had last).
    let windowSize: CGSize?

    init(browser: Browser, application: NSRunningApplication, profile: URL, asked: Double, windowSize: CGSize?) {
        self.browser = browser
        self.application = application
        self.pid = application.processIdentifier
        self.profile = profile
        self.asked = asked
        self.windowSize = windowSize
    }
}

/// Starts and stops browsers. Each one gets a new, empty profile folder inside the benchmark's own
/// temporary folder, and that folder's path is among the arguments of every process the browser
/// starts: nothing is measured or stopped unless it carries it. Browsers the person already has
/// open are other processes, with other folders, and are never touched.
final class Launcher {
    /// Extra arguments for Chrome, from --chrome-arg.
    var chromeArguments: [String] = []
    private let work: URL
    private let pidFile: URL
    private var count = 0
    private var sessions: [Session] = []

    /// - Parameters:
    ///   - work: The temporary folder profiles are made in.
    ///   - pidFile: Where the main process of each browser started is written, one number a line,
    ///     for the wrapper script to stop if this tool dies before it can.
    init(work: URL, pidFile: URL) {
        self.work = work
        self.pidFile = pidFile
    }

    /// Starts a browser on a new profile with `urls` open. `inFront` brings its window forward;
    /// otherwise it opens behind what the person is doing and takes nothing from them.
    func launch(_ browser: Browser, urls: [String], inFront: Bool, windowSize: CGSize? = nil) throws -> Session {
        count += 1
        let profile = work.appendingPathComponent("\(browser.id.rawValue)-\(count)", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = inFront
        // Without this, macOS would hand the pages to a copy that is already open: the person's own.
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        var documents: [URL] = []
        switch browser.id {
        case .base:
            configuration.environment = ["BASE_SUPPORT_DIR": profile.path]
            // Settings given as arguments hold for this process only. Base's settings are shared
            // with the person's everyday Base, so nothing is written to them:
            //   suspendAfterMinutes 0  every page stays loaded, whatever their own setting is
            //   setupCompleted YES     the first-run assistant stays closed
            //   BenchRun <folder>      marks the process as this benchmark's (Base ignores it)
            configuration.arguments = ["-suspendAfterMinutes", "0", "-setupCompleted", "YES", "-BenchRun", profile.path]
            documents = urls.compactMap(URL.init(string:))
        case .chrome:
            var arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain"]
            if let windowSize { arguments.append("--window-size=\(Int(windowSize.width)),\(Int(windowSize.height))") }
            configuration.arguments = arguments + chromeArguments + urls
        }

        let done = DispatchSemaphore(value: 0)
        var application: NSRunningApplication?
        var failure: Error?
        let finish: (NSRunningApplication?, Error?) -> Void = { app, error in
            application = app
            failure = error
            done.signal()
        }
        let asked = monotonicSeconds()
        if documents.isEmpty {
            NSWorkspace.shared.openApplication(at: browser.app, configuration: configuration, completionHandler: finish)
        } else {
            NSWorkspace.shared.open(documents, withApplicationAt: browser.app, configuration: configuration, completionHandler: finish)
        }
        guard done.wait(timeout: .now() + 60) == .success, let application else {
            throw BenchError("\(browser.name) didn't start\(failure.map { ": \($0.localizedDescription)" } ?? " within a minute").")
        }
        let session = Session(browser: browser, application: application, profile: profile, asked: asked, windowSize: windowSize)
        guard confirmOurs(session.pid, profile: profile) else {
            throw BenchError(
                "macOS answered with a \(browser.name) that this benchmark didn't start (process \(session.pid)). It was left alone; nothing was measured."
            )
        }
        record(session.pid)
        sessions.append(session)
        return session
    }

    /// The process must carry the new profile's path in its arguments. A moment is allowed for the
    /// arguments to be readable after the process starts.
    private func confirmOurs(_ pid: pid_t, profile: URL) -> Bool {
        let deadline = monotonicSeconds() + 3
        while monotonicSeconds() < deadline {
            if Processes.isOurs(pid, token: profile.path) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    private func record(_ pid: pid_t) {
        let line = Data("\(pid)\n".utf8)
        if let handle = FileHandle(forWritingAtPath: pidFile.path) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: pidFile)
        }
    }

    /// Quits a browser the way its Quit command does, and makes sure nothing of it stays behind.
    func quit(_ session: Session) {
        sessions.removeAll { $0 === session }
        let helpers = Processes.tree(root: session.pid).filter { $0 != session.pid && Processes.isOurs($0, token: session.profile.path) }
        if Processes.isAlive(session.pid) {
            session.application.terminate()
            if !waitForExit([session.pid], seconds: 10) {
                session.application.forceTerminate()
                if !waitForExit([session.pid], seconds: 3) { kill(session.pid, SIGKILL) }
            }
        }
        // Helpers end when the browser does. One that hasn't, and is still ours, is stopped.
        if !waitForExit(helpers, seconds: 5) {
            for helper in helpers where Processes.isOurs(helper, token: session.profile.path) { kill(helper, SIGKILL) }
        }
        try? FileManager.default.removeItem(at: session.profile)
    }

    func quitAll() {
        for session in sessions { quit(session) }
    }

    private func waitForExit(_ pids: [pid_t], seconds: Double) -> Bool {
        let deadline = monotonicSeconds() + seconds
        while pids.contains(where: Processes.isAlive) {
            if monotonicSeconds() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }
}

/// A browser found running that the benchmark may only look at. Arc keeps one profile per person
/// and can't be started on an empty one, so its figures are for whatever the person has open in it.
struct Bystander: Codable {
    let name: String
    let version: String
    let megabytes: Double
    let processes: Int
    let note: String

    /// Arc as it is right now: read, never started, driven or quit. Nil when it isn't running.
    static func arc() -> Bystander? {
        let app = URL(fileURLWithPath: "/Applications/Arc.app")
        let binary = app.appendingPathComponent("Contents/MacOS/Arc").path
        guard let pid = Processes.parents().keys.sorted().first(where: { path(of: $0) == binary }) else { return nil }
        let snapshot = Processes.snapshot(root: pid)
        return Bystander(
            name: "Arc", version: infoValue("CFBundleShortVersionString", in: app) ?? "?",
            megabytes: snapshot.footprintBytes.megabytes, processes: snapshot.count,
            note: "as found running, with the tabs it has open: not comparable"
        )
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
    }
}

/// Facts about the Mac and its state that change what the numbers mean.
struct SystemInfo: Codable {
    let macOS: String
    let model: String
    let chip: String
    let memoryGB: Int
    let power: String
    let lowPowerMode: Bool
    let thermalState: String
    let loadAverage: Double

    static func current() -> SystemInfo {
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        let battery = output(of: "/usr/bin/pmset", ["-g", "batt"]) ?? ""
        let thermal = ["nominal", "fair", "serious", "critical"]
        let state = ProcessInfo.processInfo.thermalState.rawValue
        return SystemInfo(
            macOS: ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""),
            model: systemValue("hw.model") ?? "Mac", chip: systemValue("machdep.cpu.brand_string") ?? "?",
            memoryGB: Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded()),
            power: battery.contains("AC Power") ? "mains" : battery.contains("Battery Power") ? "battery" : "unknown",
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalState: thermal.indices.contains(state) ? thermal[state] : "unknown", loadAverage: load[0]
        )
    }
}
