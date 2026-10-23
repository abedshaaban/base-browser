import SwiftUI

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

enum SpacePalette {
    static let colors = ["#7C5CFF", "#FF6B6B", "#2EC4B6", "#FFB020", "#3A86FF", "#FF4FA3", "#43AA8B", "#8D99AE"]
}
