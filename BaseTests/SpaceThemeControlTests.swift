import AppKit
import Observation
import SwiftUI
import Testing
@testable import Base

/// The theme picker's handles: where each drag leaves the value, without a window to drag in.
@MainActor
struct SpaceThemeControlTests {
    private let width = 216.0

    @Test func theIntensityHandleMovesWithThePointerFromWhereItWasTaken() {
        let handle = SpaceIntensitySlider.handleX(for: 0.5, width: width)
        // Taken a little off its middle: no jump, it follows the pointer.
        #expect(SpaceIntensitySlider.value(from: 0.5, dragFrom: handle + 5, to: handle + 5, width: width) == 0.5)
        let moved = SpaceIntensitySlider.value(from: 0.5, dragFrom: handle + 5, to: handle + 5 + 50, width: width)
        #expect(abs(moved - (0.5 + 50 / (width - SpaceIntensitySlider.handle.width))) < 0.0001)
    }

    @Test func aClickOnTheTrackBringsTheHandleThere() {
        let end = SpaceIntensitySlider.value(from: 0.5, dragFrom: width - 2, to: width - 2, width: width)
        #expect(end == 1)
        let start = SpaceIntensitySlider.value(from: 0.5, dragFrom: 3, to: 3, width: width)
        #expect(start == 0)
        // Wherever it lands, the handle's middle is under the pointer.
        let value = SpaceIntensitySlider.value(from: 0, dragFrom: 120, to: 120, width: width)
        #expect(abs(SpaceIntensitySlider.handleX(for: value, width: width) - 120) < 0.0001)
    }

    @Test func theIntensityStaysInRangeWhateverTheDrag() {
        #expect(SpaceIntensitySlider.value(from: 0.9, dragFrom: SpaceIntensitySlider.handleX(for: 0.9, width: width), to: 10_000, width: width) == 1)
        #expect(SpaceIntensitySlider.value(from: 0.1, dragFrom: SpaceIntensitySlider.handleX(for: 0.1, width: width), to: -10_000, width: width) == 0)
    }

    @Test func theGrainDialFollowsThePointerRoundIt() {
        let center = CGPoint(x: 32, y: 32)
        // Clockwise from the top, as the tick goes.
        #expect(SpaceGrainDial.pointerAngle(CGPoint(x: 32, y: 2), center: center) == 0)
        #expect(SpaceGrainDial.pointerAngle(CGPoint(x: 62, y: 32), center: center) == 90)
        #expect(SpaceGrainDial.pointerAngle(CGPoint(x: 32, y: 62), center: center) == 180)
        #expect(SpaceGrainDial.pointerAngle(CGPoint(x: 2, y: 32), center: center) == 270)
        // Right in the middle there is no direction to follow.
        #expect(SpaceGrainDial.pointerAngle(CGPoint(x: 33, y: 33), center: center) == nil)
        // Turned a quarter of the dial's travel, the grain goes up by a quarter, and back down.
        let quarter = SpaceGrainDial.turn / 4
        #expect(SpaceGrainDial.value(from: 0, turnedFrom: 10, to: 10 + quarter) == 0.25)
        #expect(SpaceGrainDial.value(from: 0.5, turnedFrom: 100, to: 100 - quarter) == 0.25)
        // Across the top it goes the short way, not a whole turn back.
        #expect(abs(SpaceGrainDial.value(from: 0.5, turnedFrom: 350, to: 10) - (0.5 + 20 / SpaceGrainDial.turn)) < 0.0001)
        #expect(abs(SpaceGrainDial.value(from: 0.5, turnedFrom: 10, to: 350) - (0.5 - 20 / SpaceGrainDial.turn)) < 0.0001)
        // Never past none or the most.
        #expect(SpaceGrainDial.value(from: 0, turnedFrom: 90, to: 0) == 0)
        #expect(SpaceGrainDial.value(from: 0.99, turnedFrom: 0, to: 90) == 1)
        #expect(SpaceGrainDial.angle(at: 0) == 0)
        #expect(SpaceGrainDial.angle(at: 1) == SpaceGrainDial.turn)
    }

    @Test func theFieldsDotSitsOnTheColorItPicks() throws {
        let size = CGSize(width: 268, height: 188)
        for hex in ["#7C5CFF", "#FF6B6B", "#2EC4B6", "#FFE7B8", "#3B2A8C", "#C1EBE6"] {
            let color = try #require(SpaceColor(hex: hex))
            let point = SpaceColorField.position(of: color, in: size)
            // Inside the field, the dot whole.
            #expect(point.x >= SpaceColorField.inset - 0.001 && point.x <= size.width - SpaceColorField.inset + 0.001, "\(hex)")
            #expect(point.y >= SpaceColorField.inset - 0.001 && point.y <= size.height - SpaceColorField.inset + 0.001, "\(hex)")
            // And picking there gives the same color back.
            let picked = SpaceColorField.color(at: point, in: size, from: color)
            #expect(abs(picked.hue - color.hue) < 0.001 || color.hslSaturation < 0.01, "\(hex)")
            #expect(abs(picked.hslSaturation - color.hslSaturation) < 0.001, "\(hex)")
            #expect(abs(picked.lightness - SpaceColorField.shownLightness(of: color)) < 0.001, "\(hex)")
        }
    }

    @Test func pastTheFieldsEdgeIsTheStrongestColorThatWay() {
        let size = CGSize(width: 268, height: 188)
        let current = SpaceColor(hue: 0.6, hslSaturation: 0.5, lightness: 0.5)
        let right = SpaceColorField.color(at: CGPoint(x: 1_000, y: size.height / 2), in: size, from: current)
        #expect(right.hslSaturation == 1)
        #expect(right.hue < 0.001 || right.hue > 0.999)
        // Through the grey middle, the hue stays.
        let middle = SpaceColorField.color(at: CGPoint(x: size.width / 2, y: size.height / 2), in: size, from: current)
        #expect(middle.hslSaturation == 0 && middle.hue == current.hue)
    }
}

/// The real picker, its controls pressed and dragged through AppKit as the mouse does, in a window
/// that is never shown.
@MainActor
struct SpaceThemePickerDragTests {
    /// Observed, as a space is: the picker is redrawn after each change, as in the app.
    @Observable
    final class Box {
        var theme = SpaceTheme(colorHex: "#7C5CFF")
    }

    private struct Picker {
        let window: NSWindow
        let host: NSView
        let field: PointerDragSurface.SurfaceView
        let slider: PointerDragSurface.SurfaceView
        let dial: PointerDragSurface.SurfaceView

        /// Presses at `from` in the control (its own points, from the top left), moves to each of
        /// `through`, and lets go at the last.
        func drag(_ surface: PointerDragSurface.SurfaceView, from: CGPoint, through: [CGPoint] = [], clicks: Int = 1) throws {
            func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: surface.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
                ))
                switch type {
                case .leftMouseDown: surface.mouseDown(with: event)
                case .leftMouseDragged: surface.mouseDragged(with: event)
                default: surface.mouseUp(with: event)
                }
                // SwiftUI catches up between events, as the app's run loop lets it.
                host.layoutSubtreeIfNeeded()
            }
            try send(.leftMouseDown, from)
            for point in through { try send(.leftMouseDragged, point) }
            try send(.leftMouseUp, through.last ?? from)
        }
    }

    private func picker(_ box: Box) throws -> Picker {
        let binding = Binding(get: { box.theme }, set: { box.theme = $0 })
        let host = NSHostingView(rootView: SpaceColorPicker(theme: binding).padding(16).frame(width: 300))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func surfaces(in view: NSView) -> [PointerDragSurface.SurfaceView] {
            view.subviews.flatMap { ($0 as? PointerDragSurface.SurfaceView).map { [$0] } ?? surfaces(in: $0) }
        }
        let all = surfaces(in: host)
        // The field is the big one, the dial the square one, the slider the wide short one.
        let field = try #require(all.max { $0.bounds.height < $1.bounds.height })
        let dial = try #require(all.first { $0 !== field && abs($0.bounds.width - $0.bounds.height) < 1 })
        let slider = try #require(all.first { $0 !== field && $0 !== dial })
        return Picker(window: window, host: host, field: field, slider: slider, dial: dial)
    }

    @Test func theIntensityHandleIsDraggedFromWhereItIs() throws {
        let box = Box()
        let picker = try picker(box)
        let width = picker.slider.bounds.width
        let middle = picker.slider.bounds.height / 2
        let handle = SpaceIntensitySlider.handleX(for: 0.5, width: width)
        // Taken just off its middle and moved 40 points: no jump, then exactly 40 points' worth.
        try picker.drag(picker.slider, from: CGPoint(x: handle + 4, y: middle), through: [
            CGPoint(x: handle + 24, y: middle), CGPoint(x: handle + 44, y: middle),
        ])
        let expected = 2 * (0.5 + 40 / (width - SpaceIntensitySlider.handle.width))
        #expect(abs(box.theme.intensity - expected) < 0.0001)
        // A click at the start of the track: no tint.
        try picker.drag(picker.slider, from: CGPoint(x: 2, y: middle))
        #expect(box.theme.intensity == 0)
    }

    @Test func theGrainDialTurnsAsItIsDraggedRound() throws {
        let box = Box()
        let picker = try picker(box)
        let bounds = picker.dial.bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = bounds.width / 2 - 4
        func at(_ degrees: Double) -> CGPoint {
            CGPoint(x: center.x + radius * sin(degrees * .pi / 180), y: center.y - radius * cos(degrees * .pi / 180))
        }
        // A click alone changes nothing.
        try picker.drag(picker.dial, from: at(0))
        #expect(box.theme.grain == 0)
        // Round from the top to the right, through a few points on the way.
        try picker.drag(picker.dial, from: at(0), through: [at(30), at(60), at(90)])
        #expect(abs(box.theme.grain - 90 / SpaceGrainDial.turn) < 0.0001)
        // And back a little.
        try picker.drag(picker.dial, from: at(90), through: [at(60)])
        #expect(abs(box.theme.grain - 60 / SpaceGrainDial.turn) < 0.0001)
        // A double-click takes it away.
        try picker.drag(picker.dial, from: center, clicks: 2)
        #expect(box.theme.grain == 0)
    }

    @Test func scrollingOverTheDialTurnsIt() throws {
        let box = Box()
        let picker = try picker(box)
        let scroll = try #require(picker.dial.onScroll)
        // Two quick scrolls, before the dial is redrawn: the second goes on from the first.
        scroll(-25)
        scroll(-25)
        picker.host.layoutSubtreeIfNeeded()
        #expect(abs(box.theme.grain - 0.25) < 0.0001)
        scroll(500)
        picker.host.layoutSubtreeIfNeeded()
        #expect(box.theme.grain == 0)
    }

    @Test func clickingTheFieldPicksThatColor() throws {
        let box = Box()
        let picker = try picker(box)
        let bounds = picker.field.bounds
        // Far right in the middle: the strongest red.
        try picker.drag(picker.field, from: CGPoint(x: bounds.maxX - 2, y: bounds.midY))
        let red = try #require(SpaceColor(hex: box.theme.colorHex))
        #expect(red.hue < 0.01 || red.hue > 0.99)
        #expect(red.hslSaturation > 0.97)
    }

    @Test func theDotIsDraggedFromWhereItIsTakenWithoutJumping() throws {
        let box = Box()
        let picker = try picker(box)
        let size = picker.field.bounds.size
        let color = try #require(SpaceColor(hex: box.theme.colorHex))
        let dot = SpaceColorField.position(of: color, in: size)
        // Taken 8 points right of its middle and not moved: the color stays.
        let taken = CGPoint(x: dot.x + 8, y: dot.y)
        try picker.drag(picker.field, from: taken)
        let after = try #require(SpaceColor(hex: box.theme.colorHex))
        #expect(abs(after.hue - color.hue) < 0.01)
        #expect(abs(after.hslSaturation - color.hslSaturation) < 0.01)
        // Moved: the dot goes where the pointer went, less where it was taken.
        let moved = CGPoint(x: taken.x - 30, y: taken.y + 10)
        try picker.drag(picker.field, from: taken, through: [moved])
        let expected = SpaceColorField.color(at: CGPoint(x: dot.x - 30, y: dot.y + 10), in: size, from: color)
        #expect(box.theme.colorHex == expected.hex)
    }
}
