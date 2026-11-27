import AppKit
import SwiftUI

/// Takes the mouse for a control drawn in SwiftUI (the theme picker's field, slider and dial): the
/// press, each move with the button down and the release, in the control's own points with the
/// origin at its top left. AppKit's own events, so the control answers the first click even in a
/// pop-over that isn't key, never moves the window, and can be tested without a window to click in.
struct PointerDragSurface: NSViewRepresentable {
    /// The button went down here; the count is 2 for a double-click.
    var onPress: (CGPoint, Int) -> Void
    var onDrag: (CGPoint) -> Void
    var onRelease: () -> Void = {}
    /// The scroll wheel or trackpad over the control: points scrolled, down being positive.
    var onScroll: ((CGFloat) -> Void)?
    /// The pointer over the control, and while it is held.
    var cursor: NSCursor = .pointingHand
    var heldCursor: NSCursor?

    func makeNSView(context: Context) -> SurfaceView { SurfaceView() }

    func updateNSView(_ view: SurfaceView, context: Context) {
        view.onPress = onPress
        view.onDrag = onDrag
        view.onRelease = onRelease
        view.onScroll = onScroll
        if view.cursor !== cursor {
            view.cursor = cursor
            view.window?.invalidateCursorRects(for: view)
        }
        view.heldCursor = heldCursor
    }

    final class SurfaceView: NSView {
        var onPress: (CGPoint, Int) -> Void = { _, _ in }
        var onDrag: (CGPoint) -> Void = { _ in }
        var onRelease: () -> Void = {}
        var onScroll: ((CGFloat) -> Void)?
        var cursor: NSCursor = .pointingHand
        var heldCursor: NSCursor?
        private var isHeld = false

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        override func mouseDown(with event: NSEvent) {
            isHeld = true
            heldCursor?.set()
            onPress(point(of: event), event.clickCount)
        }

        override func mouseDragged(with event: NSEvent) {
            guard isHeld else { return }
            heldCursor?.set()
            onDrag(point(of: event))
        }

        override func mouseUp(with event: NSEvent) {
            guard isHeld else { return }
            isHeld = false
            onRelease()
            cursor.set()
        }

        override func scrollWheel(with event: NSEvent) {
            guard let onScroll else { return super.scrollWheel(with: event) }
            // A wheel's notches are a line each; a trackpad gives points.
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            onScroll(delta)
        }

        private func point(of event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }
    }
}
