import AppKit
import SwiftUI

/// Choosing a space's color, as in Arc: the preset swatches, or any color at all from a pad with
/// the hues across and pale to deep down it, a saturation slider, a hex field and the screen's
/// eyedropper. Under it, how strongly the color tints the window. Used by the space pop-up, by Change Color… in the sidebar
/// and by Settings.
struct SpaceColorPicker: View {
    @Binding var colorHex: String
    @Binding var intensity: Double
    /// The pad shows from the start, rather than behind the custom swatch at the end of the presets.
    var alwaysShowsCustom = false

    /// The color as the pad holds it. Kept apart from `colorHex` so the hue isn't lost while the
    /// color is grey or black, where a hex string has none.
    @State private var picked: SpaceColor
    @State private var showsCustom: Bool
    @State private var hexText: String
    @FocusState private var isHexFocused: Bool

    init(colorHex: Binding<String>, intensity: Binding<Double>, alwaysShowsCustom: Bool = false) {
        _colorHex = colorHex
        _intensity = intensity
        self.alwaysShowsCustom = alwaysShowsCustom
        let isPreset = SpacePalette.colors.contains(colorHex.wrappedValue)
        _picked = State(initialValue: SpaceColor(hex: colorHex.wrappedValue) ?? SpaceColor(hue: 0.7, saturation: 0.64, brightness: 1))
        _showsCustom = State(initialValue: alwaysShowsCustom || !isPreset)
        _hexText = State(initialValue: colorHex.wrappedValue)
    }

    private var color: Color { Color(hex: colorHex) }
    private var isCustom: Bool { !SpacePalette.colors.contains(colorHex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            swatches
            if showsCustom {
                VStack(spacing: 10) {
                    HueLightnessPad(color: pickedBinding)
                        .frame(height: 120)
                    GradientSlider(
                        value: Binding(get: { picked.hslSaturation }, set: { saturation in
                            pickedBinding.wrappedValue = SpaceColor(hue: picked.hue, hslSaturation: saturation, lightness: picked.lightness)
                        }),
                        colors: [0.0, 1.0].map { Color(spaceColor: SpaceColor(hue: picked.hue, hslSaturation: $0, lightness: picked.lightness)) },
                        thumb: color
                    )
                    .accessibilityLabel("Saturation")
                    .help("Saturation")
                    hexRow
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            intensityRow
        }
        .animation(.snappy(duration: 0.2), value: showsCustom)
        .onChange(of: colorHex) { _, hex in
            // Changed from outside the pad (a swatch, the hex field): the pad follows.
            if picked.hex != hex, let color = SpaceColor(hex: hex) { picked = color }
            if !isHexFocused { hexText = hex }
        }
    }

    // MARK: Parts

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(SpacePalette.colors, id: \.self) { hex in
                Swatch(fill: AnyShapeStyle(Color(hex: hex)), ring: Color(hex: hex), isSelected: colorHex == hex) {
                    colorHex = hex
                }
                .help(hex)
                .frame(maxWidth: .infinity)
            }
            Swatch(
                fill: isCustom ? AnyShapeStyle(color) : AnyShapeStyle(Self.rainbow),
                ring: AnyShapeStyle(Self.rainbow),
                isSelected: isCustom
            ) {
                guard !alwaysShowsCustom else { return }
                showsCustom.toggle()
            }
            .help("Custom Color")
            .accessibilityLabel("Custom Color")
            .frame(maxWidth: .infinity)
        }
        .animation(.snappy(duration: 0.2), value: colorHex)
    }

    private var hexRow: some View {
        HStack(spacing: 8) {
            Text("#")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            TextField("Hex", text: Binding(get: { hexText.hasPrefix("#") ? String(hexText.dropFirst()) : hexText }, set: { hexText = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .focused($isHexFocused)
                .onSubmit(applyHex)
                .onChange(of: hexText) { _, text in
                    // Six digits are a whole color: shown while typing. Three may be the start of six.
                    let digits = text.filter(\.isHexDigit)
                    if digits.count == 6, let hex = SpaceColor.normalizedHex(text) { colorHex = hex }
                }
                .onChange(of: isHexFocused) { _, focused in
                    if !focused { applyHex() }
                }
            Button(action: sampleScreen) {
                Image(systemName: "eyedropper")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .pointerStyle(.link)
            .help("Pick a Color from the Screen")
            .accessibilityLabel("Pick a Color from the Screen")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
    }

    private var intensityRow: some View {
        HStack(spacing: 10) {
            Text("Intensity")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            GradientSlider(
                value: Binding(get: { intensity / SpaceTint.range.upperBound }, set: { intensity = SpaceTint.clamped($0 * SpaceTint.range.upperBound) }),
                colors: [color.opacity(0.08), color],
                thumb: color.opacity(0.35 + 0.65 * intensity / SpaceTint.range.upperBound)
            )
            .accessibilityLabel("Intensity")
            .help("How strongly the color tints the window")
        }
    }

    // MARK: Changes

    private var pickedBinding: Binding<SpaceColor> {
        Binding(get: { picked }, set: { color in
            picked = color
            colorHex = color.hex
        })
    }

    private func applyHex() {
        if let hex = SpaceColor.normalizedHex(hexText) { colorHex = hex }
        hexText = colorHex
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
                hexText = color.hex
            }
        }
    }

    /// The eyedropper while it is out: one at a time, like the pointer it replaces.
    @MainActor private static var sampler: NSColorSampler?

    static let rainbow = AngularGradient(
        colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 0.85, brightness: 1) },
        center: .center
    )
}

/// One round swatch: a ring shows round the selected one.
private struct Swatch: View {
    let fill: AnyShapeStyle
    let ring: AnyShapeStyle
    let isSelected: Bool
    let action: () -> Void

    init(fill: AnyShapeStyle, ring: some ShapeStyle, isSelected: Bool, action: @escaping () -> Void) {
        self.fill = fill
        self.ring = AnyShapeStyle(ring)
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: 22, height: 22)
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.3), radius: 1)
                    }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(ring, lineWidth: 2).opacity(isSelected ? 0.7 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Hues across, pale to deep down: white-ish pastels along the top, the pure colors across the
/// middle and deep shades along the bottom, all at the saturation chosen below. The dot is dragged
/// (or the pad clicked) to pick.
private struct HueLightnessPad: View {
    @Binding var color: SpaceColor

    /// The lightness along the pad's top and bottom edges: not quite white or black, which every
    /// hue shares and which no space needs a whole row of.
    static let lightest = 0.95
    static let darkest = 0.12

    private let inset = 9.0

    var body: some View {
        GeometryReader { area in
            let size = area.size
            let width = max(size.width - 2 * inset, 1)
            let height = max(size.height - 2 * inset, 1)
            ZStack {
                // Inset like the dot, so the color under it is the one picked.
                let edgeX = inset / max(size.width, 1)
                let edgeY = inset / max(size.height, 1)
                let span = 1 - 2 * edgeY
                // Lightness ½ (the pure color) is here, from the top.
                let middle = edgeY + span * (Self.lightest - 0.5) / (Self.lightest - Self.darkest)
                let saturation = color.hslSaturation
                let hues = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                    Color(spaceColor: SpaceColor(hue: $0, hslSaturation: saturation, lightness: 0.5))
                }
                RoundedRectangle(cornerRadius: 10)
                    .fill(LinearGradient(colors: hues, startPoint: UnitPoint(x: edgeX, y: 0.5), endPoint: UnitPoint(x: 1 - edgeX, y: 0.5)))
                // Lighter than ½ is the color mixed with white, darker mixed with black.
                RoundedRectangle(cornerRadius: 10)
                    .fill(LinearGradient(
                        stops: [
                            .init(color: .white.opacity((Self.lightest - 0.5) * 2), location: edgeY),
                            .init(color: .white.opacity(0), location: middle),
                            .init(color: .black.opacity(0), location: middle),
                            .init(color: .black.opacity((0.5 - Self.darkest) * 2), location: 1 - edgeY),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.primary.opacity(0.1))
                // The dot stays whole inside the pad: its middle travels an inset area.
                Thumb(color: Color(spaceColor: color))
                    .position(
                        x: inset + color.hue * width,
                        y: inset + (Self.lightest - min(max(color.lightness, Self.darkest), Self.lightest)) / (Self.lightest - Self.darkest) * height
                    )
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let down = min(max((drag.location.y - inset) / height, 0), 1)
                        color = SpaceColor(
                            hue: (drag.location.x - inset) / width,
                            hslSaturation: color.hslSaturation,
                            lightness: Self.lightest - down * (Self.lightest - Self.darkest)
                        )
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Hue and Lightness")
        .accessibilityValue("Hue \(Int(color.hue * 360))°, lightness \(Int(color.lightness * 100))%")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1.0 / 36 : -1.0 / 36
            color = SpaceColor(
                hue: (color.hue + step + 1).truncatingRemainder(dividingBy: 1),
                hslSaturation: color.hslSaturation, lightness: color.lightness
            )
        }
    }
}

/// A track drawn as a gradient, with a round thumb; `value` is 0…1 along it.
private struct GradientSlider: View {
    @Binding var value: Double
    let colors: [Color]
    let thumb: Color

    private static let thumbSize = 18.0

    var body: some View {
        GeometryReader { area in
            let travel = max(area.size.width - Self.thumbSize, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                    .frame(height: 10)
                Thumb(color: thumb)
                    .offset(x: min(max(value, 0), 1) * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        value = min(max((drag.location.x - Self.thumbSize / 2) / travel, 0), 1)
                    }
            )
        }
        .frame(height: Self.thumbSize)
        .accessibilityElement()
        .accessibilityValue("\(Int(value * 100))%")
        .accessibilityAdjustableAction { direction in
            value = min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1)
        }
    }
}

private struct Thumb: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }
}

extension Color {
    init(spaceColor: SpaceColor) {
        let (red, green, blue) = spaceColor.rgb
        self.init(red: red, green: green, blue: blue)
    }
}
