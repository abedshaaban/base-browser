import AppKit
import Testing
@testable import Base

/// The divider between a page and its docked tools takes the mouse itself, even when its window
/// isn't key (the tools usually have the keyboard).
@MainActor
struct DevToolsDividerTests {
    private func drag(_ side: DevToolsDock, from start: NSPoint, to end: NSPoint) throws -> (moves: [Double], began: Int, ended: Int) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let handle = DevToolsDividerHandle.HandleView(frame: NSRect(x: 200, y: 0, width: 5, height: 300))
        window.contentView?.addSubview(handle)
        handle.side = side
        var moves: [Double] = [], began = 0, ended = 0
        handle.began = { began += 1 }
        handle.moved = { moves.append($0) }
        handle.ended = { ended += 1 }
        func send(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                        clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: handle.mouseDown(with: event)
            case .leftMouseUp: handle.mouseUp(with: event)
            default: handle.mouseDragged(with: event)
            }
        }
        try send(.leftMouseDown, start)
        try send(.leftMouseDragged, NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
        try send(.leftMouseDragged, end)
        try send(.leftMouseUp, end)
        return (moves, began, ended)
    }

    @Test func draggingTowardsThePageWidensRightDockedTools() throws {
        let result = try drag(.right, from: NSPoint(x: 202, y: 150), to: NSPoint(x: 102, y: 150))
        #expect(result.began == 1)
        #expect(result.moves == [-50, -100])
        #expect(result.ended == 1)
    }

    @Test func draggingUpGrowsBottomDockedTools() throws {
        // Window points grow upwards, so up is a negative move: towards the page.
        let result = try drag(.bottom, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 100, y: 180))
        #expect(result.moves == [-40, -80])
    }

    @Test func theDividerTakesTheFirstClickInAWindowThatIsNotKey() {
        let handle = DevToolsDividerHandle.HandleView(frame: .zero)
        #expect(handle.acceptsFirstMouse(for: nil))
        #expect(!handle.mouseDownCanMoveWindow)
    }
}
