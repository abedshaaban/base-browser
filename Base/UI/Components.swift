import SwiftUI

/// Components shared by both layouts.

struct AddressPill: View {
    @Environment(BrowserStore.self) private var store
    @State private var isHovered = false

    var body: some View {
        let tab = store.selectedTab
        HStack(spacing: 6) {
            Image(systemName: icon(for: tab?.url))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(tab?.url.map(displayString) ?? "Search or enter URL")
                .foregroundStyle(tab?.url == nil ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            ExtensionToolbarItems()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.quaternary.opacity(isHovered ? 1 : 0.75), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) {
            if let tab, tab.isLoading { LoadingBar(progress: tab.estimatedProgress) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForCurrentURL() }
        .padding(.horizontal, 4)
        .help("Search or enter URL (⌘L)")
    }

    private func icon(for url: URL?) -> String {
        switch url?.scheme {
        case "https": "lock.fill"
        case "http": "exclamationmark.triangle"
        case nil: "magnifyingglass"
        default: "globe"
        }
    }

    private func displayString(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Thin progress line shown along the bottom edge of the address pill.
private struct LoadingBar: View {
    let progress: Double

    var body: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
            .scaleEffect(x: max(0.05, progress), y: 1, anchor: .leading)
            .animation(.easeOut(duration: 0.2), value: progress)
            .transition(.opacity)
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
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .help(help)
    }
}
