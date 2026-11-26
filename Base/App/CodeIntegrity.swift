import Foundation
import Security

/// Whether the app that is running is still the app on disk.
///
/// macOS checks this before it lets a program near the keychain. If the app's files were replaced
/// while it was open (an update, or a rebuild during development), the check fails and keychain
/// requests are refused without the user ever being asked. Knowing that lets us say "reopen Base"
/// instead of "access was denied".
nonisolated enum CodeIntegrity {
    static var isIntact: Bool {
        var code: SecCode?
        // If the question can't even be asked, don't claim something is wrong.
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return true }
        return SecCodeCheckValidity(code, [], nil) == errSecSuccess
    }
}
