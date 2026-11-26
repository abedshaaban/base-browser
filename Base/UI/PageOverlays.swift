import SwiftUI

/// Shown instead of the page when a navigation fails or the page crashes.
struct ErrorPageView: View {
    let tab: Tab
    let error: PageLoadError

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: error.symbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text(error.title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(error.message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if let url = error.url {
                Text(url.absoluteString)
                    .font(.callout.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 440)
                    .textSelection(.enabled)
            }
            HStack(spacing: 10) {
                if hasPageToReturnTo, error.kind != .crashed {
                    Button("Go Back") { returnToPage() }
                }
                Button(error.kind == .crashed ? "Reload" : "Try Again") { tab.retryAfterError() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
            Text(error.detail)
                .font(.caption)
                .foregroundStyle(.quaternary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    /// WebKit keeps showing the page a failed navigation set out from, so that page is still there
    /// under this one. Chromium has already put the failure in its place: the page to return to is
    /// then one step back in the tab's history.
    private var hasPageToReturnTo: Bool {
        tab.page != nil ? tab.canGoBack : tab.webView?.url != nil
    }

    private func returnToPage() {
        guard tab.page != nil else {
            tab.dismissError()
            return
        }
        tab.loadError = nil
        tab.goBack()
    }
}

/// The address of the link under the pointer, bottom-left of the page like other browsers.
struct LinkStatusBubble: View {
    let tab: Tab

    var body: some View {
        if let link = tab.hoveredLink, tab.loadError == nil {
            Text(link)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.08)))
                .frame(maxWidth: 520, alignment: .leading)
                .padding(6)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

/// A brief confirmation of an action, bottom-centre of the page: dark on any page, never in the way of the toolbar.
struct ToastView: View {
    let toast: CommandBarState.Toast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(white: 0.13).opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
        .frame(maxWidth: 440)
        .padding(.horizontal, 16)
        .padding(.bottom, 28)
        .allowsHitTesting(false)
        .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity).combined(with: .offset(y: 10)))
    }
}

extension PageSecurity {
    /// Icon for the address field; nil when there is nothing worth saying.
    var symbol: String? {
        switch self {
        case .secure: "lock.fill"
        case .notSecure: "exclamationmark.triangle.fill"
        case .local: "doc"
        case .unknown: nil
        }
    }

    var help: String {
        switch self {
        case .secure: "Connection is encrypted"
        case .notSecure: "Connection is not secure — don’t enter passwords or card numbers"
        case .local: "This page is stored on your Mac"
        case .unknown: ""
        }
    }
}
