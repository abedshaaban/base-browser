import AppKit

/// The app's entry point. Chromium needs the application object to be `BaseApplication`, and the
/// first code to ask for the shared application decides its class, so that happens here before
/// SwiftUI gets the chance.
@main
enum Main {
    static func main() {
        _ = BaseApplication.shared
        PageEngine.start()
        BaseApp.main()
    }
}
