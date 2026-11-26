import Foundation

/// Where Base keeps its files on disk. Everything persistent (state, history, extensions)
/// lives under `supportDirectory`, so one switch isolates the whole app during tests.
nonisolated enum AppPaths {
    /// True when the app was launched as the host of the unit-test bundle.
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// `BASE_SUPPORT_DIR=/some/folder` runs the app against a scratch profile instead of the real one.
    /// Handy for trying a build without touching your everyday tabs.
    static let overrideDirectory: URL? = ProcessInfo.processInfo.environment["BASE_SUPPORT_DIR"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    /// True for test runs and scratch profiles: nothing they do should leak into the real profile,
    /// so cookies and site data are kept in memory only.
    static let isIsolated = isRunningTests || overrideDirectory != nil

    /// `~/Library/Application Support/Base`, a scratch folder when overridden, or a throwaway
    /// directory under tests so a test run never reads or writes the user's real data.
    static let supportDirectory: URL = {
        let directory: URL
        if isRunningTests {
            directory = FileManager.default.temporaryDirectory.appending(path: "BaseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        } else if let overrideDirectory {
            directory = overrideDirectory
        } else {
            directory = URL.applicationSupportDirectory.appending(path: "Base", directoryHint: .isDirectory)
        }
        // History, the session and bookmarks say where the user has been: readable by them only.
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: ownerOnly)
        try? FileManager.default.setAttributes(ownerOnly, ofItemAtPath: directory.path)
        return directory
    }()
}
