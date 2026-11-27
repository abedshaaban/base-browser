import SwiftUI

extension Color {
    /// The color of a hex string ("#7C5CFF", "7c5cff" or the shorthand "#F80"); black when it isn't one.
    init(hex: String) {
        let (red, green, blue) = SpaceColor(hex: hex)?.rgb ?? (0, 0, 0)
        self.init(red: red, green: green, blue: blue)
    }

    /// For an icon drawn on a space's color: white, or dark on a pale color where white wouldn't show.
    static func onSpaceColor(_ hex: String) -> Color {
        (SpaceColor(hex: hex)?.luminance ?? 0) > 0.45 ? .black.opacity(0.7) : .white
    }
}

enum SpacePalette {
    static let colors = ["#7C5CFF", "#FF6B6B", "#2EC4B6", "#FFB020", "#3A86FF", "#FF4FA3", "#43AA8B", "#8D99AE"]
    /// Pale versions of the same eight, for light themes.
    static let pastels = ["#D9D0FF", "#FFD3D3", "#C4F0EA", "#FFE7B8", "#CFE1FF", "#FFD1E6", "#CDEBDD", "#DDE2EA"]
    /// Deep versions, for dark themes.
    static let deep = ["#3B2A8C", "#8C2F39", "#145C55", "#8A5A00", "#1D3F8F", "#86245A", "#21573F", "#3A4150"]
    /// Greys and paper tones, from light to dark.
    static let neutrals = ["#F2EFEA", "#D8CFC4", "#B9B4AC", "#8D8A86", "#6B6661", "#4A4744", "#2E2C2B", "#1A1918"]
    /// The color picker's swatches, a row at a time.
    static let pages = [colors, pastels, deep, neutrals]
    static let all = pages.flatMap(\.self)
}
