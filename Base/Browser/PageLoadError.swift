import Foundation

/// Why a page could not be shown, in words a person can act on.
/// Built from the error WebKit reports; shown by `ErrorPageView` over the web view.
struct PageLoadError: Equatable {
    enum Kind: Equatable {
        case offline, hostNotFound, cannotConnect, timedOut, insecure, invalidAddress, tooManyRedirects, fileMissing, crashed, other
    }

    var kind: Kind
    /// The address that failed, for the Retry button.
    var url: URL?
    var title: String
    var message: String
    /// Technical detail for bug reports, e.g. "NSURLErrorDomain -1009".
    var detail: String

    var symbol: String {
        switch kind {
        case .offline: "wifi.slash"
        case .insecure: "lock.slash"
        case .crashed: "exclamationmark.triangle"
        case .timedOut: "clock.badge.exclamationmark"
        case .fileMissing: "questionmark.folder"
        case .hostNotFound, .cannotConnect: "network.slash"
        default: "exclamationmark.circle"
        }
    }

    /// Returns nil for "errors" that aren't failures: a cancelled load, or one that became a download.
    init?(error: any Error, url fallbackURL: URL?) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return nil }
        // 102: frame load interrupted (download, or we cancelled the navigation). 204: handed to a media plug-in.
        if error.domain == "WebKitErrorDomain", [102, 204].contains(error.code) { return nil }

        let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? fallbackURL
        let host = url?.host() ?? "the site"

        self.url = url
        detail = "\(error.domain) \(error.code)"
        guard error.domain == NSURLErrorDomain else {
            kind = .other
            title = "This page couldn’t be loaded"
            message = error.localizedDescription
            return
        }

        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive:
            kind = .offline
            title = "You’re offline"
            message = "Check your internet connection, then try again."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            kind = .hostNotFound
            title = "Can’t find \(host)"
            message = "Check the address for typos. If it’s right, the site may be down or your DNS may be having trouble."
        case NSURLErrorCannotConnectToHost:
            kind = .cannotConnect
            title = "Can’t connect to \(host)"
            message = "The site refused the connection or isn’t running right now."
        case NSURLErrorTimedOut:
            kind = .timedOut
            title = "\(host) took too long to respond"
            message = "The site may be busy or your connection may be slow."
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
            kind = .insecure
            title = "This connection isn’t private"
            message = "Base couldn’t verify that this is really \(host). "
                + "Someone may be impersonating the site, or its security certificate is misconfigured. Don’t enter passwords or card numbers here."
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            kind = .invalidAddress
            title = "This address isn’t valid"
            message = "Check the address and try again."
        case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation:
            kind = .tooManyRedirects
            title = "\(host) redirected too many times"
            message = "Clearing this site’s cookies sometimes fixes this."
        case NSURLErrorFileDoesNotExist, NSURLErrorNoPermissionsToReadFile, NSURLErrorFileIsDirectory:
            kind = .fileMissing
            title = "File not found"
            message = "It may have been moved, renamed or deleted."
        default:
            kind = .other
            title = "This page couldn’t be loaded"
            message = error.localizedDescription
        }
    }

    /// The page's web content process died (out of memory, WebKit bug).
    static func crashed(url: URL?) -> PageLoadError {
        PageLoadError(
            kind: .crashed, url: url, title: "This page stopped working",
            message: "The page crashed or ran out of memory. Reloading usually fixes it.", detail: "Web content process terminated"
        )
    }

    private init(kind: Kind, url: URL?, title: String, message: String, detail: String) {
        self.kind = kind
        self.url = url
        self.title = title
        self.message = message
        self.detail = detail
    }
}
