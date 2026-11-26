import AppKit
import SwiftUI

/// Arc-style layout: vertical tabs on the left, page on the right.
/// When the sidebar is hidden (⌘S), hovering the window's left edge reveals it as a floating panel.
struct SidebarLayout: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(DefaultsKey.sidebarWidth) private var storedWidth: Double = 240
    @State private var isPeeking = false
    @State private var hidePeekTask: Task<Void, Never>?

    static let widthRange: ClosedRange<Double> = 180...400

    private var width: CGFloat { CGFloat(storedWidth.clamped(to: Self.widthRange)) }

    /// The panel is never removed from the hierarchy: it slides between docked, floating and hidden,
    /// so toggling doesn't rebuild the tab list and the animation stays smooth.
    private enum Mode { case docked, floating, hidden }

    private var mode: Mode {
        if store.isSidebarVisible { return .docked }
        return isPeeking ? .floating : .hidden
    }

    var body: some View {
        let mode = mode
        let isFloating = mode == .floating
        ZStack(alignment: .leading) {
            ContentArea()
                .background(RoundedRectangle(cornerRadius: 8).fill(.background).shadow(color: .black.opacity(0.18), radius: 2, y: 1))
                .padding(.vertical, 8)
                .padding(.trailing, 8)
                .padding(.leading, mode == .docked ? width : 8)
                .zIndex(1)

            SidebarPanel(isFloating: isFloating)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background { if isFloating { SpaceTintBackground() } }
                .clipShape(RoundedRectangle(cornerRadius: isFloating ? 12 : 0))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(isFloating ? 0.1 : 0)))
                .shadow(color: .black.opacity(isFloating ? 0.25 : 0), radius: 18, x: 4)
                .overlay(alignment: .trailing) {
                    if mode == .docked { SidebarResizeHandle(width: $storedWidth) }
                }
                .padding(isFloating ? 6 : 0)
                .offset(x: mode == .hidden ? -(width + 24) : 0)
                .allowsHitTesting(mode != .hidden)
                .onHover { if !store.isSidebarVisible { updatePeek($0) } }
                .zIndex(isFloating ? 2 : 0)

            if mode == .hidden {
                // Invisible strip along the window's leading edge that reveals the sidebar on hover.
                Color.clear
                    .frame(width: 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { if $0 { updatePeek(true) } }
                    .zIndex(3)
            }
        }
        .background { SpaceTintBackground() }
        .background(TrafficLightsVisibility(isVisible: mode != .hidden))
        .onChange(of: store.isSidebarVisible) { isPeeking = false }
    }

    private func updatePeek(_ hovering: Bool) {
        hidePeekTask?.cancel()
        if hovering {
            withAnimation(.sidebar) { isPeeking = true }
        } else {
            // Small grace period so brushing past the edge doesn't flicker the panel away.
            hidePeekTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                withAnimation(.sidebar) { isPeeking = false }
            }
        }
    }
}

/// Window background: translucent sidebar material tinted with the active space color.
struct SpaceTintBackground: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = Color(hex: store.activeSpace.colorHex)
        let strength = colorScheme == .dark ? 0.22 : 0.3
        LinearGradient(
            colors: [color.opacity(strength), color.opacity(strength * 0.7)],
            startPoint: .top, endPoint: .bottom
        )
        .animation(.easeInOut(duration: 0.35), value: store.activeSpace.colorHex)
        .background(VisualEffectBackground())
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Drag handle on the sidebar's trailing edge; width is persisted via `@AppStorage`.
private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var startWidth: Double?

    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startWidth ?? width
                        startWidth = start
                        width = (start + value.translation.width).clamped(to: SidebarLayout.widthRange)
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .onTapGesture(count: 2) { width = 240 }
    }
}

/// Hides the window's traffic lights while the sidebar is collapsed so they don't sit on top of the page.
private struct TrafficLightsVisibility: NSViewRepresentable {
    var isVisible: Bool

    func makeNSView(context: Context) -> WindowObservingView { WindowObservingView() }

    func updateNSView(_ view: WindowObservingView, context: Context) {
        view.isTrafficLightsVisible = isVisible
    }

    static func dismantleNSView(_ view: WindowObservingView, coordinator: ()) {
        view.isTrafficLightsVisible = true
    }

    final class WindowObservingView: NSView {
        var isTrafficLightsVisible = true { didSet { apply() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window?.standardWindowButton($0) }
            let visible = isTrafficLightsVisible
            if visible { buttons.forEach { $0.isHidden = false } }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                buttons.forEach { $0.animator().alphaValue = visible ? 1 : 0 }
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isTrafficLightsVisible else { return }
                    buttons.forEach { $0.isHidden = true }
                }
            }
        }
    }
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
