import Foundation

/// A space's color as the picker works with it: hue, saturation and brightness, each 0…1. Saved as
/// a hex string ("#7C5CFF") in `Space.colorHex`, which is all a space keeps.
nonisolated struct SpaceColor: Equatable, Sendable {
    var hue: Double
    var saturation: Double
    var brightness: Double

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = Self.clamped(hue)
        self.saturation = Self.clamped(saturation)
        self.brightness = Self.clamped(brightness)
    }

    /// The color of a hex string; nil when it isn't one (see `normalizedHex`).
    init?(hex: String) {
        guard let (red, green, blue) = Self.rgb(hex: hex) else { return nil }
        self.init(red: red, green: green, blue: blue)
    }

    /// The color with these red, green and blue parts, each 0…1.
    init(red: Double, green: Double, blue: Double) {
        let (red, green, blue) = (Self.clamped(red), Self.clamped(green), Self.clamped(blue))
        let most = max(red, green, blue)
        let least = min(red, green, blue)
        let range = most - least
        var hue = 0.0
        if range > 0 {
            if most == red {
                hue = (green - blue) / range
            } else if most == green {
                hue = 2 + (blue - red) / range
            } else {
                hue = 4 + (red - green) / range
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        self.init(hue: hue, saturation: most > 0 ? range / most : 0, brightness: most)
    }

    /// The same color by lightness, as the picker's pad lays colors out: 0 is black, 1 white, and
    /// the pure color sits at ½, so pale colors are as easy to reach as deep ones.
    init(hue: Double, hslSaturation: Double, lightness: Double) {
        let saturation = Self.clamped(hslSaturation)
        let lightness = Self.clamped(lightness)
        let value = lightness + saturation * min(lightness, 1 - lightness)
        self.init(hue: hue, saturation: value > 0 ? 2 * (1 - lightness / value) : 0, brightness: value)
    }

    var lightness: Double { brightness * (1 - saturation / 2) }

    var hslSaturation: Double {
        let lightness = lightness
        let room = min(lightness, 1 - lightness)
        return room > 0 ? (brightness - lightness) / room : 0
    }

    /// How bright the color looks (WCAG relative luminance): 0 for black, 1 for white.
    var luminance: Double {
        let (red, green, blue) = rgb
        return Self.luminance(red: red, green: green, blue: blue)
    }

    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// "#RRGGBB", upper case, as spaces save it.
    var hex: String {
        let (red, green, blue) = rgb
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    var rgb: (red: Double, green: Double, blue: Double) {
        let sector = (hue >= 1 ? 0 : hue) * 6
        let index = Int(sector)
        let fraction = sector - Double(index)
        let value = brightness
        let low = value * (1 - saturation)
        let falling = value * (1 - saturation * fraction)
        let rising = value * (1 - saturation * (1 - fraction))
        switch index {
        case 0: return (value, rising, low)
        case 1: return (falling, value, low)
        case 2: return (low, value, rising)
        case 3: return (low, falling, value)
        case 4: return (rising, low, value)
        default: return (value, low, falling)
        }
    }

    /// What was typed into the hex field, as "#RRGGBB": with or without "#", six digits or the
    /// three-digit shorthand ("#F80"), in either case. Nil for anything else.
    static func normalizedHex(_ text: String) -> String? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        switch digits.count {
        case 3: digits = digits.map { "\($0)\($0)" }.joined()
        case 6: break
        default: return nil
        }
        return "#" + digits.uppercased()
    }

    private static func rgb(hex: String) -> (Double, Double, Double)? {
        guard let normalized = normalizedHex(hex), let value = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

/// How strongly a space's color tints the window: 0 is none, 1 the usual light wash over the
/// sidebar's material, 2 the color itself nearly covering it, as Arc's themes do. Past the usual,
/// the color can be lighter or darker than the system's appearance allows text on it to be read:
/// the sidebar then takes the other appearance (`Look.isDark`), so a pale color gives a pale sidebar
/// with dark text even in dark mode.
nonisolated enum SpaceTint {
    static let range = 0.0...2.0
    static let standard = 1.0

    static func clamped(_ intensity: Double) -> Double {
        intensity.isFinite ? min(max(intensity, range.lowerBound), range.upperBound) : standard
    }

    /// What the sidebar looks like with a space's color.
    struct Look: Equatable, Sendable {
        /// How opaque the color is over the sidebar material.
        var opacity: Double
        /// Whether the sidebar (its material and text) is dark.
        var isDark: Bool
        /// How bright the sidebar comes out, the color over its material (WCAG luminance).
        var background: Double
        /// Past the usual intensity: the color is the sidebar's theme, as in Arc.
        var isThemed = false

        /// Whether a color marks things on the sidebar (its icon, the loading bar). Not on a themed
        /// sidebar, where everything is in the text color as in Arc, nor where the color wouldn't
        /// stand out.
        func showsAccent(_ colorHex: String) -> Bool {
            guard !isThemed, let color = SpaceColor(hex: colorHex) else { return false }
            return SpaceTint.contrast(color.luminance, background) >= SpaceTint.accentContrast
        }
    }

    /// The contrast an accent needs on the sidebar (WCAG's for icons and large text is 3).
    static let accentContrast = 2.5

    /// WCAG contrast ratio of two luminances, 1 (none) to 21.
    static func contrast(_ first: Double, _ second: Double) -> Double {
        (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    /// The color's opacity at the usual intensity, over the light and the dark material.
    static let usualOpacity = (light: 0.3, dark: 0.22)
    /// Its opacity at full intensity: the material barely shows through.
    static let fullOpacity = 0.9

    /// `appearance` is the one the space asks for (Light or Dark), or the system's (Auto). It is
    /// kept while text stays easy to read on the color; otherwise the sidebar takes the other one.
    static func look(colorHex: String, intensity: Double, systemIsDark: Bool, appearance: SpaceAppearance = .auto) -> Look {
        let intensity = clamped(intensity)
        let wantsDark = switch appearance {
        case .auto: systemIsDark
        case .light: false
        case .dark: true
        }
        let usual = wantsDark ? usualOpacity.dark : usualOpacity.light
        let opacity = intensity <= standard
            ? usual * intensity
            : usual + (fullOpacity - usual) * (intensity - standard) / (range.upperBound - standard)
        // What the sidebar comes out as: the color over the material (roughly grey).
        let material = wantsDark ? 0.17 : 0.92
        guard let color = SpaceColor(hex: colorHex) else {
            let grey = SpaceColor.luminance(red: material, green: material, blue: material)
            return Look(opacity: opacity, isDark: wantsDark, background: grey, isThemed: intensity > standard)
        }
        let (red, green, blue) = color.rgb
        func over(_ channel: Double) -> Double { material * (1 - opacity) + channel * opacity }
        let background = SpaceColor.luminance(red: over(red), green: over(green), blue: over(blue))
        // Contrast of white text and of black text on it (WCAG). The appearance asked for stays
        // while its text is easy to read; otherwise whichever reads better.
        let whiteText = 1.05 / (background + 0.05)
        let blackText = (background + 0.05) / 0.05
        let wantedContrast = wantsDark ? whiteText : blackText
        let isDark = wantedContrast >= 4.5 ? wantsDark : whiteText > blackText
        return Look(opacity: opacity, isDark: isDark, background: background, isThemed: intensity > standard)
    }
}

/// Light or dark sidebar for a space: the system's (Auto), or always one of them. Choosing Light or
/// Dark also makes the color pale or deep to suit (`adapted`).
nonisolated enum SpaceAppearance: String, CaseIterable, Sendable {
    case auto, light, dark

    /// The lightness a color takes in this appearance: pale in Light, deep in Dark. Nil in Auto,
    /// where a color keeps its own.
    var lightness: Double? {
        switch self {
        case .auto: nil
        case .light: 0.84
        case .dark: 0.3
        }
    }

    /// The color as this appearance shows it: the same hue and strength, its lightness set.
    func adapted(_ color: SpaceColor) -> SpaceColor {
        guard let lightness else { return color }
        return SpaceColor(hue: color.hue, hslSaturation: color.hslSaturation, lightness: lightness)
    }
}

/// Everything a space's look is made of, as the color picker edits it together.
nonisolated struct SpaceTheme: Equatable, Sendable {
    var colorHex: String
    /// How strongly the color tints the sidebar (`SpaceTint`).
    var intensity = SpaceTint.standard
    var appearance = SpaceAppearance.auto
    /// A film grain over the sidebar, 0 (none) to 1, as on paper or Arc's themes.
    var grain = 0.0

    static func clampedGrain(_ grain: Double) -> Double {
        grain.isFinite ? min(max(grain, 0), 1) : 0
    }
}
