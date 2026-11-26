import AppKit
import WebKit

/// Which engine draws web pages. Chromium is the default; WebKit stays available as a choice in
/// Settings, as the fallback when Chromium can't start, and is what the unit tests run on.
enum PageEngine: String, CaseIterable, Identifiable {
    case chromium
    case webKit = "webkit"

    static let defaultsKey = "pageEngine"

    /// The engine used when nothing was chosen in Settings.
    static let standard = PageEngine.chromium

    /// The engine this run of the app uses. Decided once at launch: switching needs a restart.
    private(set) static var current: PageEngine = .webKit

    /// True when Chromium was asked for and couldn't start, so this run fell back to WebKit.
    private(set) static var chromiumFailedToStart = false

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chromium: "Chromium"
        case .webKit: "WebKit (Safari engine)"
        }
    }

    /// One line on what choosing this engine costs and buys, for Settings.
    var tradeOff: String {
        switch self {
        case .chromium:
            "Chromium runs sites the way Chrome does. Its security fixes only arrive with a new build of Base, and extensions don’t work with it yet."
        case .webKit:
            "WebKit is part of macOS and is kept up to date by macOS updates. Extensions work, but some sites made for Chrome don’t behave as well."
        }
    }

    /// "158.0.8127.89" for the Chromium built into this copy of Base; the system's WebKit build otherwise.
    var version: String {
        switch self {
        case .chromium: ChromiumRuntime.chromiumVersion
        case .webKit: Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        }
    }

    /// The engine picked in Settings, or the standard one when nothing (or nonsense) is stored.
    static func chosen(defaults: UserDefaults = .standard) -> PageEngine {
        defaults.string(forKey: defaultsKey).flatMap(PageEngine.init(rawValue:)) ?? standard
    }

    /// What this launch should use: `BASE_ENGINE=chromium|webkit` in the environment wins over Settings.
    static func requested(environment: [String: String] = ProcessInfo.processInfo.environment, defaults: UserDefaults = .standard) -> PageEngine {
        if AppPaths.isRunningTests { return .webKit }
        if let forced = environment["BASE_ENGINE"].flatMap(PageEngine.init(rawValue:)) { return forced }
        return chosen(defaults: defaults)
    }

    /// All of Chromium's files: one folder per profile inside, next to Base's own data.
    static var rootDirectory: URL { AppPaths.supportDirectory.appending(path: "Chromium", directoryHint: .isDirectory) }

    /// Starts Chromium if it was asked for. Falls back to WebKit when it can't start (for example a
    /// build without the framework), so the app always opens.
    static func start() {
        guard requested() == .chromium else { return }
        if ChromiumRuntime.start(withRootPath: rootDirectory.path) {
            current = .chromium
            ChromiumRuntime.downloadDelegate = DownloadManager.shared
        } else {
            chromiumFailedToStart = true
            NSLog("Base: Chromium could not start; using WebKit for this run")
        }
    }
}
