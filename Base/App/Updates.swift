import Sparkle
import SwiftUI

/// New versions of Base, through Sparkle.
///
/// Once a day Sparkle reads the feed named in Info.plist (`SUFeedURL`: the latest GitHub release's
/// `appcast.xml`). When it lists a build newer than this one, Sparkle says so and offers to install
/// it; nothing is installed without the user's yes. A download is only installed if it carries a
/// signature made with the key whose public half is in Info.plist (`SUPublicEDKey`), so a feed or a
/// file swapped on the way can't install anything. Releases are made by .github/workflows/release.yml.
final class Updates {
    static let shared = Updates()

    /// Nil where updating makes no sense: a Debug build (it would offer to replace itself with a
    /// release) and a copy run against a scratch profile (tests and benchmarks; see `AppPaths`),
    /// unless that copy was given a feed of its own (`-SUFeedURL <address>`), which is how updating
    /// is tried out without the real profile.
    private let controller: SPUStandardUpdaterController?

    private init() {
        #if DEBUG
        controller = nil
        #else
        let feedGiven = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["SUFeedURL"] != nil
        controller = AppPaths.overrideDirectory == nil || feedGiven
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
        #endif
    }

    /// Starts the daily checks; called once, as the app starts.
    func start() {
        _ = controller
    }

    var canCheck: Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    /// Base → Check for Updates…: checks now, and says so also when there is nothing new.
    func checkNow() {
        controller?.checkForUpdates(nil)
    }
}

/// Base → Check for Updates…, under About Base.
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updates.shared.checkNow() }
                .disabled(!Updates.shared.canCheck)
        }
    }
}
