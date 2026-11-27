import AppKit
import SwiftUI

/// Where a drag on one of the picker's controls began. A reference, not state: it changes on every
/// press and is read on every move, and nothing is drawn from it.
final class DragStart {
    var point = CGPoint.zero
    var value = 0.0
    /// The dial: the pointer's angle at the last move.
    var angle = 0.0
    /// Where the pointer took hold of the field's dot, from its middle (see `SpaceColorField`).
    var grab: CGSize?
    /// The last value sent, and the value shown when it was: events can come faster than the
    /// control is redrawn, and each must start from what the one before it sent.
    private var sent: Double?
    private var shown: Double?

    /// The control's value as it now stands: the last one sent, unless what is shown has changed
    /// since (from somewhere else, or caught up).
    func current(_ value: Double) -> Double {
        if shown != value { shown = value; sent = nil }
        return sent ?? value
    }

    /// Sends `new` if it differs from the value as it now stands.
    func send(_ new: Double, shown value: Double, to onChange: (Double) -> Void) {
        guard new != current(value) else { return }
        sent = new
        onChange(new)
    }
}

/// How strongly the color covers the sidebar, as in Arc: a thick wave up to a tall white handle, a
/// plain track after it. The handle is dragged from wherever it is taken hold of; a click
/// elsewhere on the track brings it there. Drawn in one pass, and only when its value changes: it
/// is redrawn on every move of the pointer.
struct SpaceIntensitySlider: View, Equatable {
    let value: Double
    let onChange: (Double) -> Void
    @State private var start = DragStart()
    @State private var isHeld = false

    static let handle = CGSize(width: 22, height: 52)
    private static let height = 60.0
    private static let gap = 6.0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            Canvas { context, size in
                Self.draw(value: value, isHeld: isHeld, in: &context, size: size)
            }
            .overlay {
                PointerDragSurface(
                    onPress: { point, _ in
                        isHeld = true
                        start.point = point
                        start.value = start.current(value)
                        set(Self.value(from: start.value, dragFrom: point.x, to: point.x, width: width))
                    },
                    onDrag: { point in
                        set(Self.value(from: start.value, dragFrom: start.point.x, to: point.x, width: width))
                    },
                    onRelease: { isHeld = false }
                )
            }
        }
        .frame(height: Self.height)
        .accessibilityElement()
        .accessibilityValue("\(Int(value * 100))%")
        .accessibilityAdjustableAction { direction in
            set(min(max(start.current(value) + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }

    private func set(_ new: Double) {
        start.send(new, shown: value, to: onChange)
    }

    private static func draw(value: Double, isHeld: Bool, in context: inout GraphicsContext, size: CGSize) {
        let handleX = handleX(for: value, width: size.width)
        let middle = size.height / 2
        // After the handle: a plain, thick track.
        let trackStart = handleX + handle.width / 2 + gap
        if size.width - trackStart > 0 {
            let track = CGRect(x: trackStart, y: middle - 8, width: size.width - trackStart, height: 16)
            context.fill(Path(roundedRect: track, cornerRadius: 8), with: .style(.primary.opacity(0.1)))
        }
        // Up to it: the wave, from the start of the row to just before the handle.
        let waveEnd = handleX - handle.width / 2 - gap
        if waveEnd > 6 {
            var wave = Path()
            let amplitude = 9.0, wavelength = 24.0, inset = 3.0
            wave.move(to: CGPoint(x: inset, y: middle))
            var x = 0.0
            while inset + x < waveEnd - inset {
                x = min(x + 1.5, waveEnd - 2 * inset)
                wave.addLine(to: CGPoint(x: inset + x, y: middle - amplitude * sin(x / wavelength * 2 * .pi)))
            }
            context.stroke(wave, with: .style(.primary.opacity(0.4)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        }
        // The handle, white, lifted a little more while held.
        let knob = CGRect(x: handleX - handle.width / 2, y: middle - handle.height / 2, width: handle.width, height: handle.height)
        let shape = Path(roundedRect: knob, cornerRadius: handle.width / 2)
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(isHeld ? 0.35 : 0.25), radius: isHeld ? 5 : 3, y: 1))
            layer.fill(shape, with: .color(.white))
        }
        context.stroke(shape, with: .color(.black.opacity(0.1)), lineWidth: 0.5)
    }

    /// The middle of the handle for a value, the track being `width` wide.
    static func handleX(for value: Double, width: Double) -> Double {
        min(max(value, 0), 1) * max(width - handle.width, 1) + handle.width / 2
    }

    /// The value a drag gives: taken by the handle (or within a few points of it), the handle moves
    /// as far as the pointer has; taken anywhere else, it comes to the pointer.
    static func value(from start: Double, dragFrom startX: Double, to x: Double, width: Double) -> Double {
        let travel = max(width - handle.width, 1)
        let onHandle = abs(startX - handleX(for: start, width: width)) <= handle.width / 2 + 4
        let value = onHandle ? start + (x - startX) / travel : (x - handle.width / 2) / travel
        return min(max(value, 0), 1)
    }
}

/// The grain, as Arc's dial: a ring of dots with a white knob, turned by dragging round it (or by
/// scrolling over it). None at the top; turning clockwise adds grain, up to nearly a full turn.
/// Drawn in one pass, and only when its value changes.
struct SpaceGrainDial: View, Equatable {
    let value: Double
    let onChange: (Double) -> Void
    @State private var start = DragStart()
    @State private var isHeld = false

    static let size = 64.0
    /// How far round the tick goes, in degrees clockwise from the top, from none to the most.
    static let turn = 320.0
    private static let dots = 36
    /// The ring of dots the knob rides on, and the circle of grain inside it.
    private static let ring = size / 2 - 8.5
    private static let inner = size / 2 - 15
    private static let knob = CGSize(width: 6, height: 15)

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

    var body: some View {
        let center = CGPoint(x: Self.size / 2, y: Self.size / 2)
        ZStack {
            // Inside the ring, the grain itself.
            GrainTexture(amount: value)
                .clipShape(Circle())
                .frame(width: 2 * Self.inner, height: 2 * Self.inner)
            Canvas { context, _ in
                Self.draw(value: value, isHeld: isHeld, in: &context, center: center)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .overlay {
            PointerDragSurface(
                onPress: { point, clicks in
                    isHeld = true
                    // A double-click takes the grain away.
                    if clicks == 2 { set(0) }
                    start.value = clicks == 2 ? 0 : start.current(value)
                    start.angle = Self.pointerAngle(point, center: center) ?? 0
                },
                onDrag: { point in
                    // Too near the middle to say which way it points: wait for the pointer to move out.
                    guard let angle = Self.pointerAngle(point, center: center) else { return }
                    start.value = Self.value(from: start.value, turnedFrom: start.angle, to: angle)
                    start.angle = angle
                    set(start.value)
                },
                onRelease: { isHeld = false },
                onScroll: { delta in set(min(max(start.current(value) - delta / 200, 0), 1)) }
            )
            .clipShape(Circle())
        }
        .accessibilityElement()
        .accessibilityValue("\(Int(value * 100))%")
        .accessibilityAdjustableAction { direction in
            set(min(max(start.current(value) + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }

    private func set(_ new: Double) {
        start.send(new, shown: value, to: onChange)
    }

    private static func draw(value: Double, isHeld: Bool, in context: inout GraphicsContext, center: CGPoint) {
        let tick = angle(at: value)
        for index in 0 ..< dots {
            let degrees = Double(index) / Double(dots) * 360
            // The dots the tick has passed are a little brighter: how much grain there is.
            let isPassed = value > 0 && degrees <= tick + 0.5
            let dot = point(degrees: degrees, radius: ring, center: center)
            context.fill(
                Path(ellipseIn: CGRect(x: dot.x - 1.25, y: dot.y - 1.25, width: 2.5, height: 2.5)),
                with: .style(.primary.opacity(isPassed ? 0.7 : 0.25))
            )
        }
        context.stroke(
            Path(ellipseIn: CGRect(x: center.x - inner, y: center.y - inner, width: 2 * inner, height: 2 * inner)),
            with: .style(.primary.opacity(0.14)), lineWidth: 1
        )
        // The knob, white, across the ring and pointing out from the middle, as the slider's handle.
        let at = point(degrees: tick, radius: ring, center: center)
        var marker = context
        marker.translateBy(x: at.x, y: at.y)
        marker.rotate(by: .degrees(tick))
        let shape = Path(
            roundedRect: CGRect(x: -knob.width / 2, y: -knob.height / 2, width: knob.width, height: knob.height),
            cornerRadius: knob.width / 2
        )
        marker.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(isHeld ? 0.4 : 0.3), radius: isHeld ? 3 : 2, y: 1))
            layer.fill(shape, with: .color(.white))
        }
        marker.stroke(shape, with: .color(.black.opacity(0.15)), lineWidth: 0.5)
    }

    /// The value after the pointer has gone round from `from` to `to` degrees: by the shorter way,
    /// so crossing the top doesn't jump a whole turn.
    static func value(from value: Double, turnedFrom from: Double, to: Double) -> Double {
        var turned = (to - from).truncatingRemainder(dividingBy: 360)
        if turned > 180 { turned -= 360 }
        if turned < -180 { turned += 360 }
        return min(max(value + turned / turn, 0), 1)
    }

    /// The pointer's angle round the dial, in degrees clockwise from the top; nil within a few
    /// points of the middle.
    static func pointerAngle(_ point: CGPoint, center: CGPoint) -> Double? {
        let dx = point.x - center.x
        let dy = point.y - center.y
        guard hypot(dx, dy) > 6 else { return nil }
        let degrees = atan2(dx, -dy) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// Where the tick is for a value, in degrees clockwise from the top.
    static func angle(at value: Double) -> Double {
        min(max(value, 0), 1) * turn
    }

    private static func point(degrees: Double, radius: Double, center: CGPoint) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + radius * sin(radians), y: center.y - radius * cos(radians))
    }
}
