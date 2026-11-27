import AppKit
import SwiftUI

/// Choosing a space's theme, as in Arc. A field of color with a dot to drag: around it the hue, out
/// from its grey middle the strength. Above the field, Auto, Light or Dark; below it, rows of
/// swatches, then how strongly the color covers the sidebar (the wavy slider) and its grain (the
/// dial). The field also has the screen's eyedropper and the color's hex code. Used by the space
/// pop-up, by Change Color… in the sidebar and by Settings; the window takes each change at once.
struct SpaceColorPicker: View {
    @Binding var theme: SpaceTheme

    /// The color as the field holds it. Kept apart from the hex string so the hue isn't lost while
    /// the color is grey, where a hex string has none.
    @State private var picked: SpaceColor
    @State private var page: Int

    init(theme: Binding<SpaceTheme>) {
        _theme = theme
        let color = SpaceColor(hex: theme.wrappedValue.colorHex) ?? SpaceColor(hue: 0.7, saturation: 0.64, brightness: 1)
        _picked = State(initialValue: color)
        let hex = theme.wrappedValue.colorHex
        let appearance = theme.wrappedValue.appearance
        _page = State(initialValue: SpacePalette.pages.firstIndex { row in
            row.contains { Self.swatch($0, in: appearance).hex == hex }
        } ?? 0)
    }

    var body: some View {
        VStack(spacing: 14) {
            SpaceColorField(color: picked, grain: theme.grain) { color in live { pickedBinding.wrappedValue = color } }
                .equatable()
                .overlay(alignment: .top) { appearancePicker.padding(10) }
                .overlay(alignment: .bottom) { fieldTools.padding(10) }
                .frame(height: 200)
            swatches
            HStack(spacing: 12) {
                SpaceIntensitySlider(value: theme.intensity / SpaceTint.range.upperBound) { value in
                    live { theme.intensity = SpaceTint.clamped(value * SpaceTint.range.upperBound) }
                }
                .equatable()
                .help("Intensity: how strongly the color covers the sidebar")
                .accessibilityLabel("Intensity")
                SpaceGrainDial(value: theme.grain) { value in live { theme.grain = SpaceTheme.clampedGrain(value) } }
                    .equatable()
                    .help("Grain: turn the dial, or scroll over it")
                    .accessibilityLabel("Grain")
            }
        }
        .onChange(of: theme.colorHex) { _, hex in
            // Changed anywhere but the field (a swatch, the hex code, the eyedropper): the field follows.
            if picked.hex != hex, let color = SpaceColor(hex: hex) { picked = color }
        }
    }

    // MARK: Parts

    private var appearancePicker: some View {
        HStack(spacing: 2) {
            ForEach(SpaceAppearance.allCases, id: \.self) { appearance in
                let isSelected = theme.appearance == appearance
                Button { choose(appearance) } label: {
                    Image(systemName: appearance.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(isSelected ? 0.22 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(isSelected ? 1 : 0.7))
                .pointerStyle(.link)
                .help(appearance.title)
                .accessibilityLabel(appearance.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(.snappy(duration: 0.15), value: theme.appearance)
    }

    /// The eyedropper and the hex code, along the field's bottom edge.
    private var fieldTools: some View {
        HStack {
            Button(action: sampleScreen) {
                Image(systemName: "eyedropper")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .pointerStyle(.link)
            .help("Pick a Color from the Screen")
            .accessibilityLabel("Pick a Color from the Screen")
            Spacer()
            HexField(colorHex: $theme.colorHex)
        }
    }

    private var swatches: some View {
        HStack(spacing: 4) {
            pageButton("chevron.left", by: -1)
            HStack(spacing: 0) {
                ForEach(SpacePalette.pages[page], id: \.self) { hex in
                    let color = Self.swatch(hex, in: theme.appearance)
                    Swatch(color: Color(spaceColor: color), isSelected: theme.colorHex == color.hex) { pickSwatch(color) }
                        .frame(maxWidth: .infinity)
                        .help(color.hex)
                }
            }
            .id(page)
            .transition(.opacity)
            pageButton("chevron.right", by: 1)
        }
        .animation(.snappy(duration: 0.18), value: page)
        .animation(.snappy(duration: 0.15), value: theme.colorHex)
    }

    private func pageButton(_ symbol: String, by step: Int) -> some View {
        let target = page + step
        let isEnabled = SpacePalette.pages.indices.contains(target)
        return Button { page = target } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 16, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .secondary : .quaternary)
        .disabled(!isEnabled)
        .pointerStyle(isEnabled ? .link : nil)
        .accessibilityLabel(step < 0 ? "Previous Colors" : "More Colors")
    }

    // MARK: Changes

    /// A change made by dragging: shown at once. The sidebar eases into a new color when spaces
    /// change; while a handle is dragged, that easing would trail behind the pointer.
    private func live(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private var pickedBinding: Binding<SpaceColor> {
        Binding(get: { picked }, set: { color in
            picked = color
            theme.colorHex = color.hex
        })
    }

    /// Light and Dark make the color pale or deep to suit; Auto leaves it as it is.
    private func choose(_ appearance: SpaceAppearance) {
        theme.appearance = appearance
        pickedBinding.wrappedValue = appearance.adapted(picked)
    }

    private func pickSwatch(_ color: SpaceColor) {
        pickedBinding.wrappedValue = color
    }

    /// A swatch as it shows in an appearance: the palette's own color in Auto, pale in Light, deep
    /// in Dark. The greys stay greys either way.
    static func swatch(_ hex: String, in appearance: SpaceAppearance) -> SpaceColor {
        let color = SpaceColor(hex: hex) ?? SpaceColor(hue: 0, saturation: 0, brightness: 0.5)
        return SpacePalette.neutrals.contains(hex) ? color : appearance.adapted(color)
    }

    private func sampleScreen() {
        // Kept until the user has picked, or pressed Escape.
        let sampler = NSColorSampler()
        Self.sampler = sampler
        sampler.show { sampled in
            MainActor.assumeIsolated { Self.sampler = nil }
            guard let sampled = sampled?.usingColorSpace(.sRGB) else { return }
            let color = SpaceColor(red: sampled.redComponent, green: sampled.greenComponent, blue: sampled.blueComponent)
            MainActor.assumeIsolated {
                pickedBinding.wrappedValue = color
            }
        }
    }

    /// The eyedropper while it is out: one at a time, like the pointer it replaces.
    @MainActor private static var sampler: NSColorSampler?
}

extension SpaceAppearance {
    var title: String {
        switch self {
        case .auto: "Auto: Follow the System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .auto: "sparkles"
        case .light: "sun.max"
        case .dark: "moon.stars"
        }
    }
}

// MARK: - The color field

/// Hues all the way round, from a grey middle out to the strongest at the edges, at the color's own
/// lightness. The dot is dragged, or the field clicked, to pick. Grain lies over it as it will over
/// the sidebar.
struct SpaceColorField: View, Equatable {
    let color: SpaceColor
    let grain: Double
    let onPick: (SpaceColor) -> Void

    @State private var start = DragStart()
    @State private var isDragging = false

    /// The dot stays whole inside the field: its middle travels an area this far in from the edges.
    static let inset = 24.0
    /// The field shows colors no paler or deeper than these: past them every hue looks the same.
    static let lightnessRange = 0.22...0.86
    static let dotRadius = 19.0

    /// Redrawn only when what it shows changes, not on every change of the theme around it.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.color == rhs.color && lhs.grain == rhs.grain }

    var body: some View {
        GeometryReader { area in
            let size = area.size
            let lightness = Self.shownLightness(of: color)
            let hues = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                Color(spaceColor: SpaceColor(hue: $0, hslSaturation: 1, lightness: lightness))
            }
            let grey = Color(spaceColor: SpaceColor(hue: 0, hslSaturation: 0, lightness: lightness))
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            let dot = Self.position(of: color, in: size)
            ZStack {
                AngularGradient(colors: hues, center: .center)
                EllipticalGradient(colors: [grey, grey.opacity(0)], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                // A darker veil at the top and bottom, where the controls sit.
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.28), location: 0), .init(color: .clear, location: 0.3),
                        .init(color: .clear, location: 0.7), .init(color: .black.opacity(0.28), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                GrainTexture(amount: max(grain, 0.35))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.12)))
            .overlay {
                Dot(color: Color(spaceColor: color), isLifted: isDragging)
                    .position(dot)
                    .allowsHitTesting(false)
            }
            .overlay {
                PointerDragSurface(
                    onPress: { point, _ in
                        isDragging = true
                        start.grab = Self.grab(at: point, dot: Self.position(of: color, in: size))
                        pick(Self.color(at: Self.target(of: point, grab: start.grab), in: size, from: color))
                    },
                    onDrag: { point in
                        pick(Self.color(at: Self.target(of: point, grab: start.grab), in: size, from: color))
                    },
                    onRelease: { isDragging = false },
                    cursor: .openHand,
                    heldCursor: .closedHand
                )
                .clipShape(shape)
            }
            .animation(.snappy(duration: 0.15), value: isDragging)
        }
        .accessibilityElement()
        .accessibilityLabel("Color")
        .accessibilityValue("Hue \(Int(color.hue * 360))°, strength \(Int(color.hslSaturation * 100))%")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 / 36 : -1.0 / 36
            pick(SpaceColor(hue: (color.hue + step + 1).truncatingRemainder(dividingBy: 1), hslSaturation: color.hslSaturation, lightness: color.lightness))
        }
    }

    private func pick(_ new: SpaceColor) {
        if new != color { onPick(new) }
    }

    /// Where the pointer took hold of the dot, from its middle, when it did: the dot then keeps under
    /// the pointer as it was taken, rather than jumping to put its middle there. Nil for a click away
    /// from the dot, which then comes to the pointer.
    static func grab(at point: CGPoint, dot: CGPoint) -> CGSize? {
        let offset = CGSize(width: point.x - dot.x, height: point.y - dot.y)
        return hypot(offset.width, offset.height) <= dotRadius ? offset : nil
    }

    /// Where the dot's middle goes for the pointer at `point`.
    static func target(of point: CGPoint, grab: CGSize?) -> CGPoint {
        CGPoint(x: point.x - (grab?.width ?? 0), y: point.y - (grab?.height ?? 0))
    }

    /// The lightness the field is drawn at, and picks at: the color's own, kept where hues differ.
    static func shownLightness(of color: SpaceColor) -> Double {
        min(max(color.lightness, lightnessRange.lowerBound), lightnessRange.upperBound)
    }

    /// Half the width and height the dot travels: the field's ellipse.
    private static func radii(_ size: CGSize) -> (x: Double, y: Double) {
        (max(size.width / 2 - inset, 1), max(size.height / 2 - inset, 1))
    }

    /// Where the dot is: in the direction of its hue (as the gradient draws it, red to the right,
    /// going round clockwise), out as far as its strength.
    static func position(of color: SpaceColor, in size: CGSize) -> CGPoint {
        let (radiusX, radiusY) = radii(size)
        let angle = color.hue * 2 * .pi
        let (dx, dy) = (cos(angle), sin(angle))
        // The distance along that direction to the ellipse's edge, times the strength.
        let edge = 1 / ((dx / radiusX) * (dx / radiusX) + (dy / radiusY) * (dy / radiusY)).squareRoot()
        let distance = edge * color.hslSaturation
        return CGPoint(x: size.width / 2 + dx * distance, y: size.height / 2 + dy * distance)
    }

    /// The color at a point of the field, `current` being the color before: past the edge, the
    /// strongest in that direction.
    static func color(at point: CGPoint, in size: CGSize, from current: SpaceColor) -> SpaceColor {
        let (radiusX, radiusY) = radii(size)
        let dx = point.x - size.width / 2
        let dy = point.y - size.height / 2
        var hue = atan2(dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let strength = min(((dx / radiusX) * (dx / radiusX) + (dy / radiusY) * (dy / radiusY)).squareRoot(), 1)
        return SpaceColor(
            // Dragged right through the middle, a grey keeps the hue it had.
            hue: strength > 0.01 ? hue : current.hue,
            hslSaturation: strength,
            // A color too pale or deep for the field takes its nearest lightness there, so it can be seen.
            lightness: shownLightness(of: current)
        )
    }
}

/// The field's dot: the color, in a thick white ring. It lifts a little while dragged.
private struct Dot: View {
    let color: Color
    var isLifted = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 30, height: 30)
            .padding(4)
            .background(Circle().fill(.white))
            .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(isLifted ? 0.4 : 0.28), radius: isLifted ? 9 : 5, y: isLifted ? 4 : 2)
            .scaleEffect(isLifted ? 1.08 : 1)
    }
}

/// The color's hex code, editable: shown as typed, taken when it is a whole color.
private struct HexField: View {
    @Binding var colorHex: String
    @State private var digits = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 1) {
            Text("#").foregroundStyle(.white.opacity(0.6))
            TextField("7C5CFF", text: $digits)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .frame(width: 58)
                .focused($isFocused)
                .onSubmit(apply)
                .onChange(of: digits) { _, text in
                    // Six digits are a whole color: shown while typing. Three may be the start of six.
                    if text.filter(\.isHexDigit).count == 6, let hex = SpaceColor.normalizedHex(text) { colorHex = hex }
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused { apply() }
                }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(isFocused ? 0.6 : 0), lineWidth: 1)
        )
        .onAppear { digits = String(colorHex.dropFirst()) }
        .onChange(of: colorHex) { _, hex in
            // Unless the field already says this color (it is being typed into).
            if SpaceColor.normalizedHex(digits) != hex { digits = String(hex.dropFirst()) }
        }
        .accessibilityLabel("Hex Color")
    }

    private func apply() {
        if let hex = SpaceColor.normalizedHex(digits) { colorHex = hex }
        digits = String(colorHex.dropFirst())
    }
}

// MARK: - Swatches

/// One swatch: a ring shows round the selected one.
private struct Swatch: View {
    let color: Color
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .overlay(Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5))
                .frame(width: 22, height: 22)
                .padding(3)
                .overlay(Circle().strokeBorder(Color.primary.opacity(isSelected ? 0.6 : 0), lineWidth: 1.5))
                .scaleEffect(isHovered && !isSelected ? 1.1 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .animation(.snappy(duration: 0.12), value: isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension Color {
    init(spaceColor: SpaceColor) {
        let (red, green, blue) = spaceColor.rgb
        self.init(red: red, green: green, blue: blue)
    }
}
