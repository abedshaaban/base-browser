import AppKit
import Observation
import SwiftUI

/// Transient UI state shared by the views of one sidebar panel.
@Observable
final class SidebarState {
    /// Tab currently being dragged (for live reordering).
    var draggingTabID: UUID?
    /// Horizontal offset of an in-progress two-finger swipe between spaces.
    var swipeOffset: CGFloat = 0
    /// Space awaiting delete confirmation.
    var deletingSpaceID: UUID?
}

/// The sidebar contents: window controls, address field, the paged tab lists and the space switcher.
struct SidebarPanel: View {
    var isFloating = false
    @Environment(BrowserStore.self) private var store
    @State private var state = SidebarState()

    var body: some View {
        VStack(spacing: 8) {
            SidebarTopRow()
            SidebarAddressField()
                .padding(.horizontal, 8)
            SpacePager()
            SidebarSpaceSwitcher()
                .padding(.horizontal, 8)
        }
        .padding(.top, isFloating ? 2 : 6)
        .padding(.bottom, 8)
        .background {
            SidebarEventMonitor(
                onSwipeChanged: { state.swipeOffset = $0 },
                onSwipeEnded: finishSwipe
            )
        }
        .onDrop(of: [.text], isTargeted: nil) { _ in
            state.draggingTabID = nil
            return false
        }
        .environment(state)
    }

    private func finishSwipe(offset: CGFloat, width: CGFloat) {
        let index = store.spaces.firstIndex { $0.id == store.activeSpaceID } ?? 0
        let target = offset < 0 ? index + 1 : index - 1
        withAnimation(.snappy(duration: 0.3)) {
            state.swipeOffset = 0
            if abs(offset) > min(80, width * 0.25), store.spaces.indices.contains(target) {
                store.selectSpace(at: target)
            }
        }
    }
}

// MARK: Top row

/// Room for the traffic lights, sidebar toggle and navigation buttons. Doubles as a window drag area.
struct SidebarTopRow: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let tab = store.selectedTab
        HStack(spacing: 2) {
            Color.clear.frame(width: 70) // traffic lights
            ToolbarIconButton(systemImage: "sidebar.left", help: ShortcutMap.current.hint("Toggle Sidebar", .toggleSidebar)) {
                store.toggleSidebar()
            }
            Spacer(minLength: 0)
            DownloadsButton()
            ToolbarIconButton(systemImage: "arrow.left", help: "Back", isEnabled: tab?.canGoBack ?? false) {
                tab?.goBack()
            }
            ToolbarIconButton(systemImage: "arrow.right", help: "Forward", isEnabled: tab?.canGoForward ?? false) {
                tab?.goForward()
            }
            if tab?.isLoading == true {
                ToolbarIconButton(systemImage: "xmark", help: "Stop") { tab?.stopLoading() }
            } else {
                ToolbarIconButton(systemImage: "arrow.clockwise", help: "Reload", isEnabled: tab != nil) { tab?.reload() }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
        }
    }
}

// MARK: Address field

/// Shows the current host; clicking opens the command bar to edit the URL.
struct SidebarAddressField: View {
    @Environment(BrowserStore.self) private var store
    @State private var isHovered = false

    var body: some View {
        let tab = store.selectedTab
        let shape = RoundedRectangle(cornerRadius: 9)
        HStack(spacing: 6) {
            if let tab, let symbol = tab.security.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9))
                    .foregroundStyle(tab.security == .notSecure ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                    .help(tab.security.help)
            }
            Text(Self.displayText(for: tab?.url))
                .font(.system(size: 13))
                .foregroundStyle(tab?.url == nil ? .tertiary : .secondary)
                .lineLimit(1)
                // The end of a host name is the part that says whose site it is.
                .truncationMode(.head)
            Spacer(minLength: 0)
            ExtensionToolbarItems()
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(isHovered ? 0.09 : 0.06), in: shape)
        .overlay(alignment: .bottom) {
            if let tab { SidebarLoadingBar(tab: tab, colorHex: store.activeSpace.colorHex) }
        }
        .clipShape(shape)
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForCurrentURL() }
        .help(ShortcutMap.current.hint("Search or enter URL", .openLocation))
    }

    static func displayText(for url: URL?) -> String {
        guard let url else { return "Search or enter URL" }
        guard let host = url.host(), !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Thin progress line; isolated so progress updates only re-render this view.
private struct SidebarLoadingBar: View {
    let tab: Tab
    let colorHex: String

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color(hex: colorHex))
                .frame(width: geo.size.width * max(tab.estimatedProgress, 0.05))
                .animation(.easeOut(duration: 0.2), value: tab.estimatedProgress)
        }
        .frame(height: 2)
        .opacity(tab.isLoading ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: tab.isLoading)
    }
}
