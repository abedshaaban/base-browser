import SwiftUI
import WebKit

/// Hosts the selected tab's WKWebView. Web views are owned by tabs and moved in/out of this container.
struct WebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DispatchQueue.main.async { webView.window?.makeFirstResponder(webView) }
    }
}

/// The page area: the selected tab's web view, or an empty state.
struct ContentArea: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Group {
            if let tab = store.selectedTab {
                WebViewContainer(webView: store.webView(for: tab))
                    .id(tab.id)
            } else {
                EmptyStateView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: store.layoutMode == .sidebar ? 8 : 0))
    }
}

struct EmptyStateView: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: store.activeSpace.icon)
                .font(.system(size: 40))
                .foregroundStyle(Color(hex: store.activeSpace.colorHex))
            Text(store.activeSpace.name).font(.title2.weight(.semibold))
            Button("New Tab  ⌘T") { store.presentCommandBarForNewTab() }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
