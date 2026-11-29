import SwiftUI

/// Hosts the selected tab's Chromium page. Pages are owned by tabs and moved in and out of this container.
///
/// One container for every tab, so switching tabs swaps pages inside it: the page coming in is put
/// in front but transparent, and the one going out stays visible behind it until the new one's
/// picture is in (see `ChromiumPage.whenShowingPicture`). Swapped straight away, the new tab would
/// flash black for the tenth of a second Chromium takes to draw it.
struct ChromiumContainer: NSViewRepresentable {
    let page: ChromiumPage

    /// Longest the page going out is kept: a page still loading may take long to draw anything.
    static let longestHandover: TimeInterval = 0.3

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard Self.host(page, in: container) else { return }
        DispatchQueue.main.async { page.focus() }
    }

    /// Makes `page` the one shown in `container`, filling it. Returns false when it already is.
    static func host(_ page: ChromiumPage, in container: NSView) -> Bool {
        let view = page.view
        if view.superview === container {
            guard container.subviews.last !== view else { return false }
            // Selected again before the tab in front of it had drawn: it is still the one showing.
            for other in container.subviews where other !== view {
                other.removeFromSuperview()
                other.alphaValue = 1
            }
            view.alphaValue = 1
            return true
        }
        let outgoing = container.subviews
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        // In front and taking the clicks, but not seen yet. Not hidden: Chromium doesn't draw a
        // page whose view is hidden.
        view.alphaValue = outgoing.isEmpty ? 1 : 0
        container.addSubview(view)
        guard !outgoing.isEmpty else { return true }
        page.whenShowingPicture({ [weak container] in
            // Another tab was selected meanwhile: that one finishes the swap.
            guard let container, view.superview === container, container.subviews.last === view else { return }
            view.alphaValue = 1
            for other in container.subviews where other !== view {
                other.removeFromSuperview()
                other.alphaValue = 1
            }
        }, within: longestHandover)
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
    /// A place() is waiting for AppKit to finish moving the window (see `windowChanged`).
    private var isPlacingAgain = false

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
            for name in Self.windowChanges { center.removeObserver(self, name: name, object: watchedWindow) }
        }
        watchedWindow = window
        guard let window else { return }
        center.addObserver(self, selector: #selector(sheetWillBegin), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(sheetDidEnd), name: NSWindow.didEndSheetNotification, object: window)
        for name in Self.windowChanges { center.addObserver(self, selector: #selector(windowChanged), name: name, object: window) }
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

    /// The window moving or resizing on its own. The tools' window is a child window, which AppKit
    /// moves along with its parent: while the window is resized from its left or top edge, it does so
    /// after the tools have been placed for the new size, and they end up off by as much as the
    /// window moved. Stage Manager can move the window without telling its children at all. So the
    /// tools are placed again now and once more after AppKit is done.
    private static let windowChanges: [Notification.Name] = [
        NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification,
        NSWindow.didChangeScreenNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeMainNotification,
    ]

    @objc private func windowChanged() {
        place()
        // One more after AppKit is done, however many changes it reports meanwhile.
        guard !isPlacingAgain else { return }
        isPlacingAgain = true
        DispatchQueue.main.async { [weak self] in
            self?.isPlacingAgain = false
            self?.place()
        }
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
            .overlay(
                DevToolsDividerHandle(
                    side: side,
                    began: { sizeAtDragStart = size },
                    moved: { moved in
                        let wanted = DevToolsDock.toolsSize(wanted: sizeAtDragStart - moved, available: available)
                        // Whole points: a fraction of a point's drag needs no new layout.
                        if wanted.rounded() != draggedSize { draggedSize = wanted.rounded() }
                    },
                    ended: {
                        if let draggedSize {
                            if side == .right { width = draggedSize } else { height = draggedSize }
                        }
                        draggedSize = nil
                    }
                )
            )
    }
}

/// What takes the mouse on the divider. It is AppKit rather than a SwiftUI gesture and pointer
/// style because the tools are a window of their own: while they have the keyboard, the browser
/// window isn't key, and SwiftUI then shows no resize pointer and lets the first click only
/// bring the window forward.
struct DevToolsDividerHandle: NSViewRepresentable {
    let side: DevToolsDock
    let began: () -> Void
    /// How far the divider has been dragged, towards the right or the bottom.
    let moved: (Double) -> Void
    let ended: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.side = side
        view.began = began
        view.moved = moved
        view.ended = ended
    }

    final class HandleView: NSView {
        var side = DevToolsDock.right
        var began: () -> Void = {}
        var moved: (Double) -> Void = { _ in }
        var ended: () -> Void = {}
        private var start: NSPoint?

        private var cursor: NSCursor { side == .right ? .columnResize : .rowResize }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            // Always, not only in the key window: the tools usually have the keyboard.
            let options: NSTrackingArea.Options = [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate]
            addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
        }

        override func cursorUpdate(with event: NSEvent) { cursor.set() }
        override func mouseEntered(with event: NSEvent) { cursor.set() }
        override func mouseMoved(with event: NSEvent) { cursor.set() }
        override func mouseExited(with event: NSEvent) {
            if start == nil { NSCursor.arrow.set() }
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            cursor.set()
            began()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let now = event.locationInWindow
            // Window points grow upwards; the tools' height grows as the divider goes up.
            moved(side == .right ? now.x - start.x : start.y - now.y)
            cursor.set()
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            ended()
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { NSCursor.arrow.set() }
        }
    }
}

/// The page area: the selected tab's page, or an empty state.
struct ContentArea: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Group {
            if let tab = store.selectedTab {
                DevToolsSplit(tab: tab) {
                    ZStack {
                        if let page = store.page(for: tab) {
                            // Not one per tab: see `ChromiumContainer`.
                            ChromiumContainer(page: page)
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
            SpaceIconView(icon: store.activeSpace.icon)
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
                .pointerStyle(.link)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
