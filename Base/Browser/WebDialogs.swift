import AppKit

/// The dialogs a page can ask the browser to show: sign-in, text prompts, leaving for another app.
enum WebDialogs {
    /// HTTP sign-in (basic / digest / NTLM). Returns nil when the user cancels.
    static func credential(for challenge: URLAuthenticationChallenge) -> URLCredential? {
        let space = challenge.protectionSpace
        return credential(
            host: space.host, realm: space.realm, isEncrypted: space.receivesCredentialSecurely,
            wasRefused: challenge.previousFailureCount > 0, proposedUser: challenge.proposedCredential?.user
        )
    }

    static func credential(host: String, realm: String?, isEncrypted: Bool, wasRefused: Bool = false, proposedUser: String? = nil) -> URLCredential? {
        let (alert, user, password) = credentialAlert(host: host, realm: realm, isEncrypted: isEncrypted, wasRefused: wasRefused, proposedUser: proposedUser)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return URLCredential(user: user.stringValue, password: password.stringValue, persistence: .forSession)
    }

    /// The same question as a sheet on the page's window: the rest of the app (and every other page)
    /// keeps running while it is up. `presented` gets the sheet, so its page can take it down.
    static func credential(
        host: String, realm: String?, isEncrypted: Bool, window: NSWindow, presented: (NSWindow) -> Void = { _ in }
    ) async -> URLCredential? {
        let (alert, user, password) = credentialAlert(host: host, realm: realm, isEncrypted: isEncrypted, wasRefused: false, proposedUser: nil)
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            presented(alert.window)
        }
        guard response == .alertFirstButtonReturn else { return nil }
        return URLCredential(user: user.stringValue, password: password.stringValue, persistence: .forSession)
    }

    private static func credentialAlert(
        host: String, realm: String?, isEncrypted: Bool, wasRefused: Bool, proposedUser: String?
    ) -> (NSAlert, NSTextField, NSSecureTextField) {
        let alert = NSAlert()
        alert.messageText = "Sign in to \(host)"
        var info = wasRefused ? "That user name or password wasn’t accepted. " : ""
        // The server chooses this text: it is quoted as the site's, kept short and on one line.
        let quoted = quotedRealm(realm)
        if !quoted.isEmpty { info += "The site says: “\(quoted)”. " }
        if !isEncrypted { info += "Your password will be sent without encryption." }
        alert.informativeText = info
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")

        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        user.placeholderString = "User name"
        user.stringValue = proposedUser ?? ""
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        password.placeholderString = "Password"
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        fields.addSubview(user)
        fields.addSubview(password)
        user.nextKeyView = password
        alert.accessoryView = fields
        alert.window.initialFirstResponder = user
        return (alert, user, password)
    }

    /// Longest "realm" a sign-in prompt quotes.
    static let maxRealmLength = 100

    static func quotedRealm(_ realm: String?) -> String {
        let line = (realm ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > maxRealmLength ? String(line.prefix(maxRealmLength)) + "…" : line
    }

    enum Kind {
        case alert
        case confirm
        case prompt(defaultText: String)
    }

    struct Answer {
        var accepted = false
        var text: String?
        /// The user asked not to see more dialogs from this page.
        var suppressFurther = false

        static let dismissed = Answer()
    }

    /// Longest page-supplied text a dialog shows; a page can pass megabytes.
    static let maxMessageLength = 2_000

    /// JavaScript `alert()`, `confirm()` and `prompt()`. Shown as a sheet on the page's window when
    /// it has one, so a page that keeps opening dialogs can't lock up the whole app.
    /// `presented` gets the sheet once it is up, so its page can take it down when it goes away.
    static func javaScriptDialog(
        _ kind: Kind, message: String, origin: String?, offersSuppression: Bool, window: NSWindow?, presented: (NSWindow) -> Void = { _ in }
    ) async -> Answer {
        let alert = NSAlert()
        alert.messageText = title(forOrigin: origin)
        alert.informativeText = clipped(message)
        alert.addButton(withTitle: "OK")
        var field: NSTextField?
        switch kind {
        case .alert:
            break
        case .confirm:
            alert.addButton(withTitle: "Cancel")
        case .prompt(let defaultText):
            alert.addButton(withTitle: "Cancel")
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            input.stringValue = defaultText
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
            field = input
        }
        if offersSuppression {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don’t allow more dialogs from this page"
        }

        let response: NSApplication.ModalResponse
        if let window {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
                presented(alert.window)
            }
        } else {
            response = alert.runModal()
        }
        return Answer(
            accepted: response == .alertFirstButtonReturn,
            text: field?.stringValue,
            suppressFurther: alert.suppressionButton?.state == .on
        )
    }

    /// Dialogs are titled with the site they come from, so a page can't pass one off as the browser's.
    static func title(forOrigin origin: String?) -> String {
        guard let origin, !origin.isEmpty else { return "This page says" }
        return "\(origin) says"
    }

    static func clipped(_ message: String) -> String {
        message.count > maxMessageLength ? String(message.prefix(maxMessageLength)) + "…" : message
    }

    static func confirmOpenExternal(appName: String, pageHost: String?) -> Bool {
        openExternalAlert(appName: appName, pageHost: pageHost).runModal() == .alertFirstButtonReturn
    }

    /// The same question as a sheet on the page's window, which doesn't hold up the rest of the app.
    static func confirmOpenExternal(appName: String, pageHost: String?, window: NSWindow, completion: @escaping (Bool) -> Void) {
        openExternalAlert(appName: appName, pageHost: pageHost).beginSheetModal(for: window) { completion($0 == .alertFirstButtonReturn) }
    }

    private static func openExternalAlert(appName: String, pageHost: String?) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Open \(appName)?"
        alert.informativeText = "\(pageHost ?? "This page") wants to open a link in \(appName)."
        alert.addButton(withTitle: "Open \(appName)")
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}
