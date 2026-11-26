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

/// Hosts the selected tab's Chromium page. Pages are owned by tabs and moved in and out of this container.
struct ChromiumContainer: NSViewRepresentable {
    let page: ChromiumPage

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard Self.host(page.view, in: container) else { return }
        DispatchQueue.main.async { page.focus() }
    }

    /// Makes `view` the one thing in `container`, filling it. Returns false when it already is.
    static func host(_ view: NSView, in container: NSView) -> Bool {
        guard view.superview !== container else { return false }
        for other in container.subviews { other.removeFromSuperview() }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        return true
    }
}

/// Where the selected tab's Chromium developer tools go. Chromium keeps them in a window of their
/// own, so this holds the place and keeps that window over it (see `placeDevToolsOver:`).
struct DevToolsContainer: NSViewRepresentable {
    let page: ChromiumPage
    /// Which corners of the tools are rounded (a CACornerMask), and by how much.
    var corners: CACornerMask = []
    var radius: CGFloat = 0
    /// Something of Base's is showing over the page area (the command bar): the tools' window
    /// would be in front of it, so they step out of sight meanwhile.
    var isCovered = false

    func makeNSView(context: Context) -> DevToolsPlaceholder {
        DevToolsPlaceholder(page: page)
    }

    func updateNSView(_ placeholder: DevToolsPlaceholder, context: Context) {
        placeholder.corners = corners
        placeholder.radius = radius
        placeholder.isCovered = isCovered
        placeholder.place()
    }

    static func dismantleNSView(_ placeholder: DevToolsPlaceholder, coordinator: ()) {
        placeholder.unplace()
    }
}

/// Keeps a page's tools over itself while it is in a window, following it as it moves and resizes.
final class DevToolsPlaceholder: NSView {
    private let page: ChromiumPage
    var corners: CACornerMask = []
    var radius: CGFloat = 0
    var isCovered = false
    /// A sheet is showing on the window; the tools would be in front of it too.
    private var isSheetShowing = false
    /// The views whose moves move this one: everything it sits in.
    private var watched: [NSView] = []
    private weak var watchedWindow: NSWindow?

    init(page: ChromiumPage) {
        self.page = page
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DevToolsPlaceholder is made in code only")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchAncestors()
        if window == nil { unplace() } else { place() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        place()
    }

    func place() {
        guard let window else { return }
        if isCovered || isSheetShowing || window.attachedSheet != nil {
            unplace()
        } else {
            page.placeDevTools(over: self, rounding: corners.rawValue, radius: radius)
        }
    }

    func unplace() {
        page.unplaceDevTools(from: self)
    }

    /// SwiftUI moves the views this one sits in (the sidebar opening, the window resizing) without
    /// touching this one's own frame, so their moves are followed too. Sheets are watched for as well.
    private func watchAncestors() {
        let center = NotificationCenter.default
        for view in watched { center.removeObserver(self, name: NSView.frameDidChangeNotification, object: view) }
        watched = []
        if let watchedWindow {
            center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: watchedWindow)
            center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: watchedWindow)
        }
        watchedWindow = window
        guard let window else { return }
        center.addObserver(self, selector: #selector(sheetWillBegin), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(sheetDidEnd), name: NSWindow.didEndSheetNotification, object: window)
        var view = superview
        while let current = view {
            current.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(ancestorMoved), name: NSView.frameDidChangeNotification, object: current)
            watched.append(current)
            view = current.superview
        }
    }

    @objc private func ancestorMoved() {
        place()
    }

    @objc private func sheetWillBegin() {
        isSheetShowing = true
        place()
    }

    @objc private func sheetDidEnd() {
        isSheetShowing = false
        // The window lets go of the sheet just after saying so.
        DispatchQueue.main.async { [weak self] in self?.place() }
    }
}

/// A tab's page with its developer tools docked beside or below it while they are open.
/// Chromium only: WebKit docks its own inspector inside the web view's container.
struct DevToolsSplit<Page: View>: View {
    let tab: Tab
    @ViewBuilder var page: Page
    @Environment(BrowserStore.self) private var store
    @AppStorage(DevToolsDock.sideKey) private var side = DevToolsDock.right
    @AppStorage(DevToolsDock.widthKey) private var width = 520.0
    @AppStorage(DevToolsDock.heightKey) private var height = 320.0
    /// The tools' size while the divider is being dragged; saved when it is let go.
    @State private var draggedSize: Double?
    @State private var sizeAtDragStart = 0.0

    var body: some View {
        if PageEngine.current == .chromium {
            GeometryReader { area in
                // One layout type for both edges, so the page keeps its view when the tools move.
                let stack = side == .right ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                let available = side == .right ? area.size.width : area.size.height
                let size = DevToolsDock.toolsSize(wanted: draggedSize ?? (side == .right ? width : height), available: available)
                stack {
                    page
                    // A page that took the whole screen (a video) keeps it; its tools wait behind.
                    if tab.hasDevTools, !store.isPageFullscreen, let tools = tab.page {
                        divider(size: size, available: available)
                        DevToolsContainer(page: tools, corners: roundedCorners, radius: cornerRadius,
                                          isCovered: store.commandBar.isPresented || store.spaceEditor != nil)
                            .id(tab.id)
                            .frame(width: side == .right ? size : nil, height: side == .bottom ? size : nil)
                    }
                }
            }
        } else {
            page
        }
    }

    /// The page area has rounded corners in the sidebar layout (see `ContentArea`); the tools round
    /// the ones they cover. Corners as macOS counts them: y grows upwards.
    private var cornerRadius: CGFloat { store.layoutMode == .sidebar ? 8 : 0 }
    private var roundedCorners: CACornerMask {
        side == .right ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }

    /// The strip between page and tools; dragging it resizes the tools.
    private func divider(size: Double, available: Double) -> some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: side == .right ? DevToolsDock.dividerThickness : nil, height: side == .bottom ? DevToolsDock.dividerThickness : nil)
            .contentShape(Rectangle())
            .pointerStyle(side == .right ? .columnResize : .rowResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        if draggedSize == nil { sizeAtDragStart = size }
                        let moved = side == .right ? drag.translation.width : drag.translation.height
                        draggedSize = DevToolsDock.toolsSize(wanted: sizeAtDragStart - moved, available: available)
                    }
                    .onEnded { _ in
                        if let draggedSize {
                            if side == .right { width = draggedSize } else { height = draggedSize }
                        }
                        draggedSize = nil
                    }
            )
    }
}

/// The page area: the selected tab's web view, or an empty state.
struct ContentArea: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Group {
            if let tab = store.selectedTab {
                DevToolsSplit(tab: tab) {
                    ZStack {
                        switch PageEngine.current {
                        case .webKit:
                            WebViewContainer(webView: store.webView(for: tab))
                                .id(tab.id)
                        case .chromium:
                            ChromiumContainer(page: store.page(for: tab))
                                .id(tab.id)
                        }
                        if let error = tab.loadError {
                            ErrorPageView(tab: tab, error: error)
                        }
                    }
                    .overlay(alignment: .bottomLeading) { LinkStatusBubble(tab: tab) }
                    .overlay(alignment: .topTrailing) {
                        if store.findBar.isPresented { FindBar() }
                    }
                }
            } else {
                EmptyStateView()
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.commandBar.toast { ToastView(toast: toast) }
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
            if store.isPrivate {
                Text("Pages you open here aren’t added to history, and cookies and site data are discarded when you close this window. "
                    + "Downloads are kept, and websites and your network can still see what you do.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button(["New Tab", ShortcutMap.current[.newTab]?.display].compactMap(\.self).joined(separator: "  ")) { store.presentCommandBarForNewTab() }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
