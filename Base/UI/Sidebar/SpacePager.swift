import AppKit
import SwiftUI

/// Lays out every space's tab list side by side and slides to the active one,
/// following the fingers during a two-finger swipe.
struct SpacePager: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        let spaces = store.spaces
        let index = spaces.firstIndex { $0.id == store.activeSpaceID } ?? 0
        GeometryReader { geo in
            let width = geo.size.width
            HStack(alignment: .top, spacing: 0) {
                ForEach(spaces) { space in
                    SpaceTabList(space: space)
                        .frame(width: width, height: geo.size.height)
                        // Off-screen pages must not catch clicks meant for the web page beside the sidebar.
                        .allowsHitTesting(space.id == store.activeSpaceID)
                }
            }
            .offset(x: -CGFloat(index) * width + displayedOffset(index: index, count: spaces.count, width: width))
            .animation(.snappy(duration: 0.3), value: index)
        }
        .clipped()
        .contentShape(Rectangle())
    }

    /// Rubber-bands when there is no space to swipe to.
    private func displayedOffset(index: Int, count: Int, width: CGFloat) -> CGFloat {
        let offset = max(-width, min(width, state.swipeOffset))
        let hasNeighbor = offset < 0 ? index < count - 1 : index > 0
        return hasNeighbor ? offset : offset * 0.25
    }
}

/// Invisible view that turns horizontal two-finger trackpad swipes inside the sidebar into a paging offset.
/// Uses a local event monitor so it never interferes with hit testing of the views on top.
struct SidebarEventMonitor: NSViewRepresentable {
    var onSwipeChanged: (CGFloat) -> Void
    var onSwipeEnded: (_ offset: CGFloat, _ width: CGFloat) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onSwipeChanged = onSwipeChanged
        view.onSwipeEnded = onSwipeEnded
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onSwipeChanged: ((CGFloat) -> Void)?
        var onSwipeEnded: ((CGFloat, CGFloat) -> Void)?

        private var monitor: Any?
        /// nil = undecided, true = horizontal swipe we own, false = let it scroll.
        private var isTracking: Bool?
        private var offset: CGFloat = 0
        private var swallowsMomentum = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.window === window, event.hasPreciseScrollingDeltas else { return event }
            let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
            if !event.momentumPhase.isEmpty { return swallowsMomentum ? nil : event }

            if event.phase.contains(.began) {
                isTracking = isInside ? nil : false
                offset = 0
                swallowsMomentum = false
            }
            if isTracking == nil, abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY) > 0.5 {
                isTracking = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.2
            }
            guard isTracking == true else { return event }

            if event.phase.contains(.changed) || event.phase.contains(.began) {
                // Make the content follow the fingers regardless of the "natural scrolling" setting.
                let delta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
                offset += delta
                onSwipeChanged?(offset)
            } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                onSwipeEnded?(offset, bounds.width)
                isTracking = false
                swallowsMomentum = true
                offset = 0
            }
            return nil
        }
    }
}
