import AppKit
import SwiftUI

/// A space's icon is either an SF Symbol name or a single emoji, kept in the same `icon` string so
/// saved spaces need nothing new. A symbol name is plain ASCII and an emoji never is, which is how
/// the two are told apart.
nonisolated enum SpaceIcon {
    static func isEmoji(_ icon: String) -> Bool {
        // One character, not plain ASCII (so not "1" or "#", which count as emoji to Unicode), with
        // an emoji in it: "1️⃣" is a "1" made an emoji by the marks after it.
        icon.count == 1 && icon.unicodeScalars.contains { !$0.isASCII } && icon.unicodeScalars.contains { $0.properties.isEmoji }
    }

    /// The last emoji in what was typed or picked, so typing a second one replaces the first.
    static func emoji(in text: String) -> String? {
        text.reversed().map(String.init).first(where: isEmoji)
    }

    /// For menus, which only show images: an emoji is drawn into one the size of a menu symbol.
    @MainActor
    static func menuImage(_ icon: String) -> NSImage? {
        guard isEmoji(icon) else { return NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        let text = NSAttributedString(string: icon, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let size = text.size()
        return NSImage(size: size, flipped: false) { _ in
            text.draw(at: .zero)
            return true
        }
    }
}

/// A space's icon as a view. An emoji is text, so it takes the font size given around it like the
/// symbol does, and keeps its own colors.
struct SpaceIconView: View {
    let icon: String

    var body: some View {
        if SpaceIcon.isEmoji(icon) {
            Text(icon)
        } else {
            Image(systemName: icon)
        }
    }
}

/// A menu row for a space: its name with its icon, emoji or symbol.
struct SpaceMenuLabel: View {
    let title: String
    let icon: String

    var body: some View {
        if let image = SpaceIcon.menuImage(icon) {
            Label { Text(title) } icon: { Image(nsImage: image) }
        } else {
            Text(title)
        }
    }
}

/// Choosing a space's icon: a grid of symbols, and a field for an emoji instead, typed or picked
/// from the system's emoji palette. Used by the space pop-up and by Change Icon… in the sidebar.
struct SpaceIconPicker: View {
    @Binding var icon: String
    let color: Color
    /// The emoji field takes the keyboard when the picker appears, so an emoji can be typed at once.
    var focusesEmojiField = false
    /// Return in the emoji field.
    var onSubmit: () -> Void = {}

    /// What is in the emoji field: the space's emoji, or empty while it has a symbol.
    @State private var emojiText = ""
    @FocusState private var isEmojiFocused: Bool

    static let symbols = [
        "circle.fill", "house.fill", "briefcase.fill", "star.fill", "heart.fill", "bolt.fill",
        "flame.fill", "leaf.fill", "moon.fill", "sun.max.fill", "cloud.fill", "book.fill",
        "graduationcap.fill", "hammer.fill", "paintbrush.fill", "gamecontroller.fill", "music.note", "film.fill",
        "cart.fill", "airplane", "globe", "terminal.fill", "chevron.left.forwardslash.chevron.right", "person.fill",
    ]

    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    IconCell(icon: symbol, isSelected: icon == symbol, color: color) {
                        icon = symbol
                        emojiText = ""
                    }
                }
            }
            emojiRow
        }
        .onAppear {
            if SpaceIcon.isEmoji(icon) { emojiText = icon }
            // Once the picker is in its window.
            if focusesEmojiField { DispatchQueue.main.async { isEmojiFocused = true } }
        }
    }

    /// Any emoji can be the icon instead: typed into the field, or picked from the system's
    /// emoji palette, which types into whatever field has focus.
    private var emojiRow: some View {
        let isSelected = SpaceIcon.isEmoji(icon)
        return HStack(spacing: 8) {
            TextField("Or type an emoji", text: $emojiText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($isEmojiFocused)
                .onSubmit(onSubmit)
                .onChange(of: emojiText) { _, text in
                    guard let emoji = SpaceIcon.emoji(in: text) else {
                        // Not an emoji (letters, a symbol name): nothing to show, and the icon stays.
                        if !text.isEmpty { emojiText = "" }
                        return
                    }
                    icon = emoji
                    if text != emoji { emojiText = emoji }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(isSelected ? color.opacity(0.18) : .primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(isSelected ? 0.5 : 0), lineWidth: 1.5))
            Button("Choose Emoji…") {
                isEmojiFocused = true
                NSApp.orderFrontCharacterPalette(nil)
            }
            .buttonStyle(.borderless)
            .pointerStyle(.link)
            .foregroundStyle(color)
        }
        .animation(.snappy(duration: 0.15), value: isSelected)
    }
}

private struct IconCell: View {
    let icon: String
    let isSelected: Bool
    let color: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(isSelected ? color.opacity(0.18) : .primary.opacity(isHovered ? 0.07 : 0))
                )
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(isSelected ? 0.5 : 0), lineWidth: 1.5))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .animation(.snappy(duration: 0.15), value: isSelected)
    }
}
