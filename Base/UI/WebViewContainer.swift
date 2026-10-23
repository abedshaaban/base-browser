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
        for view in container.subviews {
            // A docked inspector lives in this container too; close it with the tab it belongs to.
            if let previous = view as? WKWebView { WebInspector.close(for: previous) }
            view.removeFromSuperview()
        }
        webView.removeFromSuperview()
        // Autoresizing (not constraints) so WebKit can resize the web view when it docks the Web Inspector beside it.
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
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
