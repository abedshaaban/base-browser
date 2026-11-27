import AppKit
import SwiftUI

/// Arc-style layout: vertical tabs on the left, page on the right.
/// When the sidebar is hidden (⌘S), hovering the window's left edge reveals it as a floating panel.
struct SidebarLayout: View {
    @Environment(BrowserStore.self) private var store
    /// The system's appearance. The sidebar may take the other one (see `SpaceTint.look`).
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage(DefaultsKey.sidebarWidth) private var storedWidth: Double = SidebarLayout.defaultWidth
    /// Here rather than in the panel: a held tab is drawn above the page too, which the panel's clip would cut off.
    @State private var sidebarState = SidebarState()
    @State private var isPeeking = false
    @State private var hidePeekTask: Task<Void, Never>?
    @State private var isPointerOverPeek = false

    /// The narrowest still fits the top row's shortest form (traffic lights, downloads and the menu
    /// that holds the rest) without squeezing the buttons.
    static let widthRange: ClosedRange<Double> = 180...400
    static let defaultWidth: Double = 260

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
        let space = store.activeSpace
        let look = SpaceTint.look(
            colorHex: space.colorHex, intensity: space.tintIntensity, systemIsDark: systemScheme == .dark, appearance: space.appearance
        )
        let sidebarScheme: ColorScheme = look.isDark ? .dark : .light
        ZStack(alignment: .leading) {
            ContentArea()
                .background(RoundedRectangle(cornerRadius: 8).fill(.background).shadow(color: .black.opacity(0.18), radius: 2, y: 1))
                .padding(.vertical, 8)
                .padding(.trailing, 8)
                .padding(.leading, mode == .docked ? width : 8)
                .zIndex(1)

            SidebarPanel(isFloating: isFloating)
                .environment(\.colorScheme, sidebarScheme)
                .environment(\.systemColorScheme, systemScheme)
                .environment(\.sidebarLook, look)
                .sidebarInk(isDark: look.isDark)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background { if isFloating { SpaceTintBackground(look: look) } }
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

            SidebarDragOverlay()
                .environment(\.colorScheme, sidebarScheme)
                .environment(\.sidebarLook, look)
                .sidebarInk(isDark: look.isDark)
                .zIndex(4)
        }
        .coordinateSpace(.named(SidebarDrag.coordinateSpace))
        .background { SidebarDragMonitor(state: sidebarState, store: store) }
        .environment(sidebarState)
        .background { SpaceTintBackground(look: look) }
        .background(TrafficLightsVisibility(isVisible: mode != .hidden))
        .onChange(of: store.isSidebarVisible) { isPeeking = false }
        .onChange(of: sidebarState.isBusy) { _, busy in
            // The picker or question closed with the pointer elsewhere: the sidebar goes too.
            if !busy, isPeeking, !isPointerOverPeek { updatePeek(false) }
        }
    }

    private func updatePeek(_ hovering: Bool) {
        isPointerOverPeek = hovering
        // A tab carried out over the page from the peeking sidebar shouldn't take the sidebar away
        // with it, nor should moving to a picker it opened (its own window, over the page).
        if !hovering, sidebarState.drag.isActive || sidebarState.isBusy { return }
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

extension EnvironmentValues {
    /// The system's appearance, inside the sidebar, which may have taken the other one for its
    /// space's color (`SpaceTint.look`). Pop-overs and menus from the sidebar are drawn by the
    /// system in its appearance, so their contents use this one: see `systemAppearance()`. Nil
    /// outside the sidebar, where nothing has changed it.
    @Entry var systemColorScheme: ColorScheme?
    /// What the sidebar looks like with the active space's color, for its accents (`showsAccent`).
    @Entry var sidebarLook = SpaceTint.Look(opacity: 0, isDark: false, background: 1)
}

extension View {
    /// For the contents of a pop-over or menu shown from the sidebar: the system's appearance, as
    /// the pop-over or menu itself has, rather than the sidebar's. Without it a menu's icons take
    /// the sidebar's ink, black on a dark menu over a light space. Changes nothing elsewhere.
    func systemAppearance() -> some View {
        modifier(SystemAppearance())
    }

    /// The sidebar's text: near-solid white or black over the space's color, as in Arc, rather
    /// than the system's grey label colors, which wash out on a strong color. `.primary`,
    /// `.secondary` and `.tertiary` inside take these.
    func sidebarInk(isDark: Bool) -> some View {
        let ink: Color = isDark ? .white : .black
        return foregroundStyle(
            ink.opacity(isDark ? 0.95 : 0.86),
            ink.opacity(isDark ? 0.72 : 0.6),
            ink.opacity(isDark ? 0.5 : 0.4)
        )
    }
}

private struct SystemAppearance: ViewModifier {
    @Environment(\.systemColorScheme) private var systemScheme

    func body(content: Content) -> some View {
        if let systemScheme {
            content
                .environment(\.colorScheme, systemScheme)
                // The system's label colors again, not the sidebar's ink.
                .foregroundStyle(Color.primary, Color.secondary, Color.primary.opacity(0.3))
        } else {
            content
        }
    }
}

/// Window background: translucent sidebar material tinted with the active space color, as strongly
/// and in the appearance `look` says.
struct SpaceTintBackground: View {
    let look: SpaceTint.Look
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let space = store.activeSpace
        let color = Color(hex: space.colorHex)
        // Fading a little towards the bottom, unless the color covers the material.
        let fade = 0.7 + 0.3 * look.opacity
        LinearGradient(
            colors: [color.opacity(look.opacity), color.opacity(look.opacity * fade)],
            startPoint: .top, endPoint: .bottom
        )
        .overlay { GrainTexture(amount: space.grain) }
        .animation(.easeInOut(duration: 0.35), value: space.colorHex)
        .animation(.easeInOut(duration: 0.2), value: look)
        .animation(.easeInOut(duration: 0.2), value: space.grain)
        .background(VisualEffectBackground(isDark: look.isDark))
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        if view.appearance?.name != appearance?.name { view.appearance = appearance }
    }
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
                        let start = startWidth ?? width.clamped(to: SidebarLayout.widthRange)
                        startWidth = start
                        width = (start + value.translation.width).clamped(to: SidebarLayout.widthRange)
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .onTapGesture(count: 2) { width = SidebarLayout.defaultWidth }
    }
}

/// Hides the window's traffic lights while the sidebar is collapsed so they don't sit on top of the page,
/// and sets them a little lower than macOS does for a window without a toolbar, with room above
/// them as in Arc. The sidebar's top row lines its buttons up with them wherever they end up.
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
        var isTrafficLightsVisible = true { didSet { if isTrafficLightsVisible != oldValue { apply() } } }
        /// From the window's top edge to the middle of the buttons. macOS puts them at 16.
        static let lightsMiddle: CGFloat = 21
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            apply()
            guard let window else { return }
            // AppKit lays the buttons out again on its own (resizing, leaving full screen, the
            // window becoming key), and puts them back where they were: so they are moved again.
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification,
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeLights() }
                }
            }
            // And whenever it moves them for any other reason (showing them again does): placing
            // them changes nothing the second time, so this settles at once.
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap({ window.standardWindowButton($0) }) {
                button.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: button, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeLights() }
                })
            }
            placeLights()
        }

        override func layout() {
            super.layout()
            placeLights()
        }

        /// Makes the titlebar's button container tall enough to hold the buttons at `lightsMiddle`
        /// and centres them in it, keeping their own horizontal places. Not in full screen, where
        /// the buttons live in the menu bar's titlebar instead.
        private func placeLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            let height = ((Self.lightsMiddle - close.frame.height / 2) * 2 + close.frame.height).rounded()
            var frame = container.frame
            if frame.height != height || frame.minY != window.frame.height - height {
                frame.size.height = height
                frame.origin.y = window.frame.height - height
                container.frame = frame
            }
            for button in buttons {
                let y = ((height - button.frame.height) / 2).rounded()
                if button.frame.minY != y { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
            }
        }

        private func apply() {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window?.standardWindowButton($0) }
            let visible = isTrafficLightsVisible
            if visible { buttons.forEach { $0.isHidden = false } }
            placeLights()
            // Hiding or showing them, AppKit puts the zoom button back at its usual height without
            // saying so (no frame notification): placed again once AppKit is done, and again when
            // they are hidden, so they come back in place.
            DispatchQueue.main.async { [weak self] in self?.placeLights() }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                buttons.forEach { $0.animator().alphaValue = visible ? 1 : 0 }
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.isTrafficLightsVisible { buttons.forEach { $0.isHidden = true } }
                    self.placeLights()
                    DispatchQueue.main.async { [weak self] in self?.placeLights() }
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
