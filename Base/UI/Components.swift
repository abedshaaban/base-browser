import SwiftUI

/// Components shared by both layouts.

struct AddressPill: View {
    @Environment(BrowserStore.self) private var store
    @State private var isHovered = false

    var body: some View {
        let tab = store.selectedTab
        HStack(spacing: 6) {
            Image(systemName: tab?.security.symbol ?? (tab?.url == nil ? "magnifyingglass" : "globe"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tab?.security == .notSecure ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(width: 14)
                .help(tab?.security.help ?? "")
            Text(tab?.url.map(displayString) ?? "Search or enter URL")
                .foregroundStyle(tab?.url == nil ? .tertiary : .secondary)
                .lineLimit(1)
                // The end of a host name is the part that says whose site it is.
                .truncationMode(.head)
            Spacer(minLength: 4)
            ExtensionToolbarItems()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.quaternary.opacity(isHovered ? 1 : 0.75), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) {
            if let tab { AddressLoadingBar(tab: tab) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForCurrentURL() }
        .padding(.horizontal, 4)
        .help(ShortcutMap.current.hint("Search or enter URL", .openLocation))
    }

    private func displayString(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Thin progress line shown along the bottom edge of the address pill.
/// Its own view, so load progress redraws this line and not the whole pill.
private struct AddressLoadingBar: View {
    let tab: Tab

    var body: some View {
        if tab.isLoading {
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
                .scaleEffect(x: max(0.05, tab.estimatedProgress), y: 1, anchor: .leading)
                .animation(.easeOut(duration: 0.2), value: tab.estimatedProgress)
                .transition(.opacity)
        }
    }
}

struct FaviconView: View {
    let tab: Tab

    var body: some View {
        Group {
            if let image = tab.favicon ?? FaviconLoader.shared.cached(for: tab.url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "globe").foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .opacity(tab.isSuspended ? 0.6 : 1)
    }
}

/// Small borderless icon button with a hover highlight, used in toolbars.
struct ToolbarIconButton: View {
    let systemImage: String
    var help: String = ""
    var isEnabled = true
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(
                    isHovered && isEnabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(isEnabled ? .link : nil)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .help(help)
    }
}
