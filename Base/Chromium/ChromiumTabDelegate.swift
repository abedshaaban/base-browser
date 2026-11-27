import AppKit

/// Carries what a Chromium page reports over to its tab.
final class ChromiumTabDelegate: NSObject, ChromiumPageDelegate {
    weak var tab: Tab?
    /// What the sites in the page showing now have been allowed to use.
    private var grantedPermissions = ChromiumSafety.Grants()
    /// The permission question on screen, if any; it goes away with the page that asked.
    private weak var permissionSheet: NSWindow?
    /// The page's dialogs and sign-in questions on screen. They go away with the page that asked.
    private let dialogSheets = NSHashTable<NSWindow>.weakObjects()
    /// The sign-in question on screen, and the site it is for.
    private var signIn: (sheet: NSWindow?, origin: String?) = (nil, nil)
    /// Where the tab was last allowed to head. A sign-in prompt may come from there before it arrives.
    private var requestedAddress: String?
    /// True once any document has arrived in this page.
    private var hasShownPage = false
    /// The address the current load failed at. Chromium puts up its own page for the failure under
    /// that address; anything else arriving means the tab has moved on from the failure.
    private var failedAddress: String?

    init(tab: Tab) { self.tab = tab }

    func chromiumPage(_ page: ChromiumPage, didChangeAddress address: String) {
        // Chromium only reports an address once it is safe to show: the page's own for navigations a
        // page started, the destination right away for ones the user started.
        guard let tab, let url = URL(string: address), !address.isEmpty else { return }
        // A pop-up starts out blank; show nothing rather than "about:blank" until its page arrives.
        if address == "about:blank", tab.url == nil { return }
        guard tab.url != url else { return }
        tab.url = url
        // Pages that move around without loading (a video site going from one video to the next)
        // never "finish" again; the session still has to follow them.
        tab.owner?.scheduleSave()
    }

    func chromiumPage(_ page: ChromiumPage, didChangeTitle title: String) {
        guard let tab, !title.isEmpty else { return }
        // Chromium's own page for a failure ("Privacy error") is hidden behind Base's error page.
        if tab.loadError != nil, failedAddress != nil, page.address == failedAddress { return }
        guard title != "about:blank" else {
            // A pop-up starts out blank and keeps its (empty) name until its page arrives. A tab
            // that was sent to the blank page must not keep the name of the page it left.
            if tab.url?.absoluteString == "about:blank" { tab.title = "" }
            return
        }
        tab.title = title
    }

    func chromiumPage(_ page: ChromiumPage, didChangeLoading isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        guard let tab else { return }
        if isLoading, !tab.isLoading { failedAddress = nil }
        tab.isLoading = isLoading
        tab.pageHistoryChanged(canGoBack: canGoBack, canGoForward: canGoForward)
        if isLoading {
            // A load Chromium starts by itself (it tries a failed page again) doesn't take Base's
            // error page down; one that arrives does (see chromiumPageDidStartLoad).
            tab.navigationStarted(keepsError: true)
        } else {
            tab.endNavigation()
        }
    }

    func chromiumPage(_ page: ChromiumPage, didChangeProgress progress: Double) {
        tab?.estimatedProgress = progress
    }

    func chromiumPageDidStartLoad(_ page: ChromiumPage) {
        // Chromium calls this once the new document has been committed.
        guard let tab else { return }
        hasShownPage = true
        tab.documentArrived(fromHistory: page.showsDocumentFromHistory)
        // A document other than Chromium's page for the failure: the error is over. (An http site
        // that has no working https fails at its https address first, then arrives over http.)
        if failedAddress == nil || page.address != failedAddress { tab.loadError = nil }
        let url = page.address.flatMap(URL.init(string:))
        // Security: the lock is decided by what Chromium says about the connection, not by the
        // address alone. Chromium's own error page commits under the https address that failed.
        tab.navigationCommitted(to: url, hasOnlySecureContent: !page.hasInsecureContent)
        pageChanged(to: page.address)
        let zoom = ZoomStore.shared.zoom(for: url)
        if abs(page.zoomFactor - zoom) > 0.001 { page.zoomFactor = zoom }
    }

    func chromiumPage(_ page: ChromiumPage, didFinishLoadWithStatus status: Int) {
        guard let tab else { return }
        tab.securityChanged(hasOnlySecureContent: !page.hasInsecureContent)
        // Chromium shows a page of its own for a failed load, and that page "finishes" too. Nothing
        // was visited: Base's error page is up and the address stays out of the history.
        guard tab.loadError == nil else {
            tab.owner?.scheduleSave()
            return
        }
        // A page brought back whole by Back or Forward can finish before its title is reported
        // again; the history must not get the address with the title of the page that was left.
        if let title = page.title, !title.isEmpty, title != "about:blank" { tab.title = title }
        tab.owner?.didFinishNavigation(in: tab)
    }

    func chromiumPage(_ page: ChromiumPage, didFailLoadOf address: String, code: Int, text: String) {
        guard let tab else { return }
        if code != ChromiumLoadFailure.aborted { failedAddress = address }
        tab.navigationFailed(ChromiumLoadFailure.error(code: code, text: text, address: address), currentURL: page.address.flatMap(URL.init(string:)))
    }

    func chromiumPage(_ page: ChromiumPage, didChangeIconAddresses addresses: [String]) {
        guard let tab, let pageURL = page.address.flatMap(URL.init(string:)) else { return }
        let isPrivate = tab.owner?.isPrivate == true
        let host = pageURL.host()
        Task {
            let image = await FaviconLoader.shared.favicon(forPage: pageURL, iconAddresses: addresses.compactMap(URL.init(string:)), isPrivate: isPrivate)
            // A slow answer must not land on the next site the tab went to.
            if let image, tab.url?.host() == host { tab.favicon = image }
        }
    }

    func chromiumPage(_ page: ChromiumPage, didHoverLink address: String) {
        tab?.hoveredLink = address.isEmpty ? nil : address
    }

    func chromiumPage(_ page: ChromiumPage, pageForNewTabWithAddress address: String, inBackground: Bool) -> ChromiumPage? {
        guard let tab, let store = tab.owner else { return nil }
        return store.openChromiumTab(after: tab, profileID: tab.profileID, select: !inBackground)
    }

    func chromiumPage(_ page: ChromiumPage, shouldNavigateTo address: String, userGesture: Bool) -> Bool {
        let navigation = ChromiumSafety.navigation(to: address)
        // Chromium's own pages are refused whether or not the page still has its tab.
        guard let tab else { return navigation != .refuse }
        switch navigation {
        case .load:
            requestedAddress = address
            return true
        case .refuse:
            NSLog("Base: refused to open one of Chromium's internal pages in a tab (\(ChromiumSafety.scheme(of: address) ?? "?"):)")
            return false
        case .external:
            break
        }
        // mailto:, tel:, app links: hand over to the app that owns them instead of failing to load.
        // An address that can't be read is not handed to anyone.
        guard let url = URL(string: address) else { return false }
        guard case .openExternally(let needsConfirmation) = ExternalURLPolicy.disposition(for: url, isUserClick: userGesture) else { return true }
        if tab.prompts.allowsExternalOpen(isUserClick: userGesture) {
            // Named after the page that is really showing; `tab.url` may already be an address the
            // user typed, and the page being left must not get to ask in that site's name.
            let pageHost = ChromiumSafety.host(of: page.address)
            // Done once this call has returned, and the question is a sheet on the page's window:
            // Chromium (every page, not just this one) stands still while it is kept waiting in here.
            // A page with no window to ask on doesn't get to start another app.
            DispatchQueue.main.async { [weak window = page.view.window] in
                guard let window, window.isVisible else { return }
                ExternalURLPolicy.openExternally(url, needsConfirmation: needsConfirmation, from: pageHost, window: window)
            }
        }
        return false
    }

    /// A new document arrived in the tab: what the last one was allowed, or was asking, ends here.
    private func pageChanged(to address: String?) {
        grantedPermissions.reset()
        requestedAddress = nil
        if let sheet = permissionSheet { sheet.sheetParent?.endSheet(sheet, returnCode: .abort) }
        // A sign-in for the page that asked stays up: Chromium puts a page of its own under the
        // question while it waits. One for a site the tab has left goes.
        if let sheet = signIn.sheet, ChromiumSafety.origin(of: address) != signIn.origin { sheet.sheetParent?.endSheet(sheet, returnCode: .abort) }
    }

    func chromiumPageDidRequestClose(_ page: ChromiumPage) {
        guard let tab else { return }
        // A tab pinned to its space stays in the sidebar; only its page goes.
        tab.owner?.dismiss(tab)
    }

    func chromiumPageDidCrash(_ page: ChromiumPage) {
        tab?.didCrash()
    }

    func chromiumPageDidStartDownload(_ page: ChromiumPage) {
        // A tab opened just to fetch a file would otherwise be left behind showing a blank page.
        guard let tab, !hasShownPage else { return }
        tab.owner?.close(tab, remember: false)
    }

    func chromiumPage(_ page: ChromiumPage, showContextMenuFor info: ChromiumContextInfo) {
        guard let tab, let store = tab.owner, page.view.window != nil else { return }
        let menu = PageContextMenu(tab: tab, store: store).chromiumMenu(for: info, page: page)
        // Chromium measures from the top of the page; the view is flipped to match.
        menu.popUp(positioning: nil, at: info.location, in: page.view)
    }

    func chromiumPage(_ page: ChromiumPage, didFind count: Int, current: Int) {
        guard let tab, let store = tab.owner, store.selectedTab?.id == tab.id else { return }
        store.findReported(count: count, current: current)
    }

    // The parameters are the bridge protocol's.
    // swiftlint:disable function_parameter_count
    /// Shows a page's dialog on its own window, so the rest of the app stays reachable.
    /// Dialogs from tabs that aren't showing, or from a page the user silenced, are dismissed unanswered.
    func chromiumPage(
        _ page: ChromiumPage, showDialogOfKind kind: Int, message: String, defaultText: String, origin: String,
        completion: @escaping (Bool, String?) -> Void
    ) {
        // A page with no window to show it on would get a dialog that stops the whole app instead.
        guard let tab, let window = page.view.window, !tab.prompts.isSuppressed, tab.owner?.selectedTab?.id ?? tab.id == tab.id else {
            completion(false, nil)
            return
        }
        let dialog: WebDialogs.Kind = switch kind {
        case 0: .alert
        case 1: .confirm
        default: .prompt(defaultText: defaultText)
        }
        // An about:blank or data: frame has no host of its own; name the page it sits in. That is
        // the page really showing: `tab.url` may already be an address the user typed, and the page
        // being left must not get to put up a dialog in that site's name.
        let host = ChromiumSafety.host(of: origin) ?? ChromiumSafety.host(of: page.address)
        let offersSuppression = tab.prompts.registerDialog()
        Task {
            let answer = await WebDialogs.javaScriptDialog(
                dialog, message: message, origin: host, offersSuppression: offersSuppression, window: window
            ) { [weak self] in self?.dialogSheets.add($0) }
            if answer.suppressFurther { tab.prompts.isSuppressed = true }
            completion(answer.accepted, answer.text)
        }
    }
    // swiftlint:enable function_parameter_count

    func chromiumPage(_ page: ChromiumPage, confirmLeaving completion: @escaping (Bool) -> Void) {
        guard let window = page.view.window else {
            completion(true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Leave this page?"
        alert.informativeText = "Changes you made may not be saved."
        alert.addButton(withTitle: "Leave")
        alert.addButton(withTitle: "Stay")
        alert.beginSheetModal(for: window) { completion($0 == .alertFirstButtonReturn) }
        dialogSheets.add(alert.window)
    }

    func chromiumPageDidResetDialogs(_ page: ChromiumPage) {
        // Only the ones up now: by the time they are taken down, the next page may have asked.
        let sheets = dialogSheets.allObjects
        dialogSheets.removeAllObjects()
        guard !sheets.isEmpty else { return }
        // Taking a sheet down answers it, which calls back into Chromium: not from inside its call.
        DispatchQueue.main.async {
            for sheet in sheets { sheet.sheetParent?.endSheet(sheet, returnCode: .abort) }
        }
    }

    /// HTTP sign-in. The prompt names the server that asks (with its port), not the page, and says
    /// when the password would travel unencrypted.
    func chromiumPage(_ page: ChromiumPage, needsCredentialsFor request: ChromiumSignInRequest, completion: @escaping (String?, String?) -> Void) {
        let (host, address, isProxy) = (request.host, request.address, request.comesFromProxy)
        // A tab the user isn't looking at doesn't get to put a password prompt over another page:
        // it shows the server's "sign-in needed" answer, and asks when it is reloaded in view.
        guard let tab, let window = page.view.window, tab.owner?.selectedTab?.id ?? tab.id == tab.id else {
            completion(nil, nil)
            return
        }
        // Only the site the tab shows, or is on its way to, may ask. (A proxy stands in front of
        // every site, so it is named as what it is instead.)
        guard isProxy || ChromiumSafety.signInBelongsToPage(address: address, pageAddresses: [page.address, requestedAddress]) else {
            NSLog("Base: ignored a sign-in request from a different site than the page (\(host))")
            completion(nil, nil)
            return
        }
        // One question at a time: a page can't stack sign-in prompts up on the window.
        guard window.attachedSheet == nil else {
            completion(nil, nil)
            return
        }
        let server = ChromiumSafety.serverName(host: host, port: request.port, address: isProxy ? "" : address)
        Task {
            let credential = await WebDialogs.credential(
                host: isProxy ? "the proxy \(server)" : server, realm: request.realm,
                // What a proxy is told is not covered by the page's own encryption.
                isEncrypted: !isProxy && ChromiumSafety.isEncrypted(address), window: window
            ) { [weak self] in self?.signIn = ($0, ChromiumSafety.origin(of: address)) }
            signIn = (nil, nil)
            completion(credential?.user, credential?.password)
        }
    }

    func chromiumPage(_ page: ChromiumPage, origin: String, wantsPermissions permissions: [String], completion: @escaping (Bool) -> Void) {
        // A tab the user isn't looking at is refused without a question.
        guard let tab, let window = page.view.window, tab.owner?.selectedTab?.id ?? tab.id == tab.id else {
            completion(false)
            return
        }
        // Only what there is wording for; the bridge has already refused the rest.
        guard !permissions.isEmpty, permissions.allSatisfy(SitePermission.known.contains) else {
            completion(false)
            return
        }
        let pageAddress = page.address
        // Asked once per visit: a site that was allowed the camera isn't asked again until the page
        // reloads. Remembered for that site only, not for whatever else is or comes into the tab.
        if grantedPermissions.covers(permissions, origin: origin, pageAddress: pageAddress) {
            completion(true)
            return
        }
        // One question at a time; a page can't stack them up.
        guard permissionSheet == nil else {
            completion(false)
            return
        }
        let requester = ChromiumSafety.requester(origin: origin, pageAddress: pageAddress)
        let alert = NSAlert()
        alert.messageText = SitePermission.question(host: requester.host, embeddedIn: requester.embeddedIn, permissions: permissions)
        alert.informativeText = "This lasts until you leave or reload the page."
        alert.addButton(withTitle: "Don’t Allow")
        alert.addButton(withTitle: "Allow")
        permissionSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.permissionSheet = nil
            let allowed = response == .alertSecondButtonReturn
            if allowed { self?.grantedPermissions.allow(permissions, origin: origin, pageAddress: pageAddress) }
            completion(allowed)
        }
    }

    func chromiumPage(_ page: ChromiumPage, didChangeFullscreen isFullscreen: Bool) {
        tab?.owner?.pageFullscreenChanged(isFullscreen, in: page)
    }

    func chromiumPageWithdrewPermissionRequest(_ page: ChromiumPage) {
        // Ended as a "no": nothing is remembered as allowed.
        if let sheet = permissionSheet { sheet.sheetParent?.endSheet(sheet, returnCode: .abort) }
    }
}

/// The wording for a site asking to use something on this Mac.
nonisolated enum SitePermission {
    /// Everything a site can be allowed. Anything else is refused before a question is put together.
    static let known: Set<String> = ["camera", "microphone", "location", "clipboard"]

    /// `embeddedIn` is the page's host when the one asking is a frame from another site inside it.
    static func question(host: String?, embeddedIn: String? = nil, permissions: [String]) -> String {
        let names = permissions.map { permission in
            switch permission {
            case "camera": "your camera"
            case "microphone": "your microphone"
            case "location": "your location"
            case "clipboard": "what you copied to the clipboard"
            default: "“\(permission)”"
            }
        }
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : names.first ?? "this Mac"
        var who = host ?? "This page"
        if let embeddedIn, embeddedIn != host { who += " (shown inside \(embeddedIn))" }
        return "\(who) wants to use \(list)"
    }
}

/// Turns Chromium's network error numbers into the errors Base's error page already understands.
nonisolated enum ChromiumLoadFailure {
    /// Chromium's "the load was stopped" (a download, a cancelled navigation): not a failure.
    static let aborted = -3

    static func error(code: Int, text: String, address: String) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: text.isEmpty ? "Chromium error \(code)" : text]
        if let url = URL(string: address) { info[NSURLErrorFailingURLErrorKey] = url }
        return NSError(domain: NSURLErrorDomain, code: urlErrorCode(for: code), userInfo: info)
    }

    /// The closest `NSURLError` for a Chromium net error (net_error_list.h).
    static func urlErrorCode(for code: Int) -> Int {
        if let known = urlErrorCodes[code] { return known }
        // The rest of the certificate errors.
        return (-219 ... -200).contains(code) ? NSURLErrorSecureConnectionFailed : NSURLErrorUnknown
    }

    private static let urlErrorCodes: [Int: Int] = [
        aborted: NSURLErrorCancelled,
        -106: NSURLErrorNotConnectedToInternet,
        -105: NSURLErrorCannotFindHost, -137: NSURLErrorCannotFindHost,
        -102: NSURLErrorCannotConnectToHost, -104: NSURLErrorCannotConnectToHost, -109: NSURLErrorCannotConnectToHost,
        -7: NSURLErrorTimedOut, -118: NSURLErrorTimedOut,
        -100: NSURLErrorNetworkConnectionLost, -101: NSURLErrorNetworkConnectionLost,
        -310: NSURLErrorHTTPTooManyRedirects,
        -300: NSURLErrorBadURL, -301: NSURLErrorBadURL, -302: NSURLErrorBadURL,
        -6: NSURLErrorFileDoesNotExist,
        -201: NSURLErrorServerCertificateHasBadDate,
        -202: NSURLErrorServerCertificateUntrusted,
        -113: NSURLErrorSecureConnectionFailed, -107: NSURLErrorSecureConnectionFailed,
    ]
}
