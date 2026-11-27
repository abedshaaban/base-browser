import AppKit
import Observation
import SwiftUI

/// Transient UI state shared by the views of one sidebar panel.
@Observable
final class SidebarState {
    /// The tab or pinned folder being dragged, if one is.
    let drag = SidebarDrag()
    /// Horizontal offset of an in-progress two-finger swipe between spaces.
    var swipeOffset: CGFloat = 0
    /// Space awaiting delete confirmation.
    var deletingSpaceID: UUID?
    /// Pinned folder whose name is being edited in place.
    var renamingFolderID: UUID?
    /// Pinned folder awaiting the choice of what happens to the tabs inside.
    var deletingFolderID: UUID?
    /// Space whose name is being edited in place, in its header.
    var renamingSpaceID: UUID?
    /// Space whose header has the icon picker open (Change Icon…).
    var changingIconSpaceID: UUID?
    /// Space whose header has the color picker open (Change Color…).
    var changingColorSpaceID: UUID?

    /// Something in the sidebar is open (a picker, a name being edited, a question): a peeking
    /// sidebar stays out while it is, though the pointer may be over the picker's own window.
    var isBusy: Bool {
        renamingFolderID != nil || renamingSpaceID != nil || deletingSpaceID != nil || deletingFolderID != nil
            || changingIconSpaceID != nil || changingColorSpaceID != nil
    }
}

/// The sidebar contents: window controls, address field, the paged tab lists and the space switcher.
struct SidebarPanel: View {
    var isFloating = false
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        VStack(spacing: 8) {
            SidebarTopRow()
            SidebarAddressField()
                .padding(.horizontal, 8)
            SidebarSpaces()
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

/// The favorites over the spaces' pages. They are the same in every space, so only the pages slide
/// when the space changes (and rubber-band past the first and last); the favorites stay put.
private struct SidebarSpaces: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let drag = state.drag
        let tiles = SidebarFavorites.slots(store.favorites, hiding: drag.item, gap: drag.target?.favoritesGap, isFavorite: store.isFavorite)
        VStack(spacing: 0) {
            if let tiles {
                SidebarFavoritesGrid(tiles: tiles)
                    .transition(.opacity)
            }
            SpacePager()
        }
        // The pages move down as the grid comes in, and up as it goes, rather than jumping.
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: tiles?.map(\.id))
    }
}

// MARK: Top row

/// Room for the traffic lights, sidebar toggle and navigation buttons. Doubles as a window drag area.
/// The buttons line up with the traffic lights wherever macOS puts them (they moved in macOS 26),
/// rather than with a fixed guess: same middle, and the toggle a little after the green button.
struct SidebarTopRow: View {
    @Environment(BrowserStore.self) private var store
    @State private var lights = TrafficLightsPlacement()

    var body: some View {
        // A narrow sidebar keeps back and forward, and folds the sidebar toggle and reload into a
        // menu at the end, as Arc does, rather than squeezing the buttons into each other. Narrower
        // still, back and forward go into the menu too.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                ToolbarIconButton(systemImage: "sidebar.left", help: ShortcutMap.current.hint("Toggle Sidebar", .toggleSidebar)) {
                    store.toggleSidebar()
                }
                Spacer(minLength: 8)
                navigationButtons
                reloadButton
            }
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                navigationButtons
                SidebarTopRowMenu()
            }
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                DownloadsButton()
                SidebarTopRowMenu(includesNavigation: true)
            }
        }
        .padding(.leading, lights.leading)
        .padding(.trailing, 8)
        .offset(y: lights.offsetY)
        .frame(height: 28)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
        }
        // Measured on the row's own frame, which neither the padding nor the offset above moves.
        .background { TrafficLightsReader(placement: $lights) }
    }
}

extension SidebarTopRow {
    @ViewBuilder
    private var navigationButtons: some View {
        let tab = store.selectedTab
        DownloadsButton()
        ToolbarIconButton(systemImage: "arrow.left", help: "Back", isEnabled: tab?.canGoBack ?? false) {
            tab?.goBack()
        }
        ToolbarIconButton(systemImage: "arrow.right", help: "Forward", isEnabled: tab?.canGoForward ?? false) {
            tab?.goForward()
        }
    }

    @ViewBuilder
    private var reloadButton: some View {
        let tab = store.selectedTab
        if tab?.isLoading == true {
            ToolbarIconButton(systemImage: "xmark", help: "Stop") { tab?.stopLoading() }
        } else {
            ToolbarIconButton(systemImage: "arrow.clockwise", help: "Reload", isEnabled: tab != nil) { tab?.reload() }
        }
    }
}

/// The narrow top row's last button: reload (or stop) and the sidebar toggle, with their shortcuts;
/// in the narrowest sidebar, back and forward first.
private struct SidebarTopRowMenu: View {
    var includesNavigation = false
    @Environment(BrowserStore.self) private var store
    @State private var isHovered = false

    var body: some View {
        Menu {
            items.systemAppearance()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("More")
    }

    @ViewBuilder private var items: some View {
        let tab = store.selectedTab
        let keys = ShortcutMap.current
        if includesNavigation {
            Button("Back", systemImage: "arrow.left") { tab?.goBack() }
                .keyboardShortcut(keys.keyboard(.back))
                .disabled(tab?.canGoBack != true)
            Button("Forward", systemImage: "arrow.right") { tab?.goForward() }
                .keyboardShortcut(keys.keyboard(.forward))
                .disabled(tab?.canGoForward != true)
            Divider()
        }
        if tab?.isLoading == true {
            Button("Stop Loading", systemImage: "xmark") { tab?.stopLoading() }
                .keyboardShortcut(keys.keyboard(.stopLoading))
        } else {
            Button("Reload", systemImage: "arrow.clockwise") { tab?.reload() }
                .keyboardShortcut(keys.keyboard(.reload))
                .disabled(tab == nil)
        }
        Button("Toggle Sidebar", systemImage: "sidebar.left") { store.toggleSidebar() }
            .keyboardShortcut(keys.keyboard(.toggleSidebar))
    }
}

/// Where the row's buttons go, from where the traffic lights are.
struct TrafficLightsPlacement: Equatable {
    /// From the row's leading edge to the sidebar toggle.
    var leading: CGFloat = 80
    /// Moves the buttons so their middle is the traffic lights' middle.
    var offsetY: CGFloat = 0

    /// Space between the green button and the sidebar toggle's hover background.
    static let gap: CGFloat = 10
    /// With no traffic lights in the row (full screen): the plain sidebar margin.
    static let bare = TrafficLightsPlacement(leading: 8, offsetY: 0)
}

/// Reads the traffic lights' frame against the row and reports how to place the buttons. Measured
/// again whenever the window lays out, resizes or changes full screen.
private struct TrafficLightsReader: NSViewRepresentable {
    @Binding var placement: TrafficLightsPlacement

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.report = { new in if new != placement { placement = new } }
        view.measureSoon()
    }

    final class ReaderView: NSView {
        var report: ((TrafficLightsPlacement) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measureSoon() }
                }
            }
            measureSoon()
        }

        override func layout() {
            super.layout()
            measureSoon()
        }

        /// After the current layout pass: the result changes SwiftUI state.
        func measureSoon() {
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        private func measure() {
            guard let window else { return }
            guard !window.styleMask.contains(.fullScreen),
                  // Hidden with the sidebar, the buttons keep their place: measured all the same.
                  let zoom = window.standardWindowButton(.zoomButton), zoom.window === window else {
                report?(.bare)
                return
            }
            // Both in window coordinates, which go up: a button above the row's middle has the larger y.
            let lights = zoom.convert(zoom.bounds, to: nil)
            let row = convert(bounds, to: nil)
            let placement = TrafficLightsPlacement(
                leading: max(8, (lights.maxX - row.minX + TrafficLightsPlacement.gap).rounded()),
                offsetY: (row.midY - lights.midY).rounded()
            )
            report?(placement)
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
        .background(.primary.opacity(isHovered ? 0.11 : 0.07), in: shape)
        .overlay(alignment: .bottom) {
            if let tab { SidebarLoadingBar(tab: tab, colorHex: store.activeSpace.colorHex) }
        }
        .clipShape(shape)
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .onTapGesture { store.presentCommandBarForCurrentURL() }
        .pointerStyle(.link)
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
    @Environment(\.sidebarLook) private var look

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(look.showsAccent(colorHex) ? AnyShapeStyle(Color(hex: colorHex)) : AnyShapeStyle(.primary))
                .frame(width: geo.size.width * max(tab.estimatedProgress, 0.05))
                .animation(.easeOut(duration: 0.2), value: tab.estimatedProgress)
        }
        .frame(height: 2)
        .opacity(tab.isLoading ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: tab.isLoading)
    }
}
