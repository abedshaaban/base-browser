import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key plus modifiers, in a form that can be saved, compared and shown ("⇧⌘T").
nonisolated struct KeyShortcut: Codable, Hashable, Sendable {
    nonisolated struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1)
        static let shift = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
        static let control = Modifiers(rawValue: 8)
    }

    /// A lowercase character (`"t"`, `"["`) or the name of a special key (`"left"`, `"tab"`, `"f5"`).
    var key: String
    var modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    // MARK: Special keys

    static let escapeKeyCode: UInt16 = 53

    nonisolated struct SpecialKey: Sendable {
        let name: String
        let keyCode: UInt16
        let glyph: String
        let character: Character
    }

    static let specialKeys: [SpecialKey] = {
        var keys = [
            SpecialKey(name: "left", keyCode: 123, glyph: "←", character: KeyEquivalent.leftArrow.character),
            SpecialKey(name: "right", keyCode: 124, glyph: "→", character: KeyEquivalent.rightArrow.character),
            SpecialKey(name: "down", keyCode: 125, glyph: "↓", character: KeyEquivalent.downArrow.character),
            SpecialKey(name: "up", keyCode: 126, glyph: "↑", character: KeyEquivalent.upArrow.character),
            SpecialKey(name: "tab", keyCode: 48, glyph: "⇥", character: KeyEquivalent.tab.character),
            SpecialKey(name: "return", keyCode: 36, glyph: "↩", character: KeyEquivalent.return.character),
            SpecialKey(name: "space", keyCode: 49, glyph: "Space", character: KeyEquivalent.space.character),
            SpecialKey(name: "delete", keyCode: 51, glyph: "⌫", character: KeyEquivalent.delete.character),
            SpecialKey(name: "forwardDelete", keyCode: 117, glyph: "⌦", character: KeyEquivalent.deleteForward.character),
            SpecialKey(name: "escape", keyCode: 53, glyph: "⎋", character: KeyEquivalent.escape.character),
            SpecialKey(name: "home", keyCode: 115, glyph: "↖", character: KeyEquivalent.home.character),
            SpecialKey(name: "end", keyCode: 119, glyph: "↘", character: KeyEquivalent.end.character),
            SpecialKey(name: "pageUp", keyCode: 116, glyph: "⇞", character: KeyEquivalent.pageUp.character),
            SpecialKey(name: "pageDown", keyCode: 121, glyph: "⇟", character: KeyEquivalent.pageDown.character),
        ]
        // F1…F12, in AppKit's function-key character range.
        let functionKeyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, keyCode) in functionKeyCodes.enumerated() {
            guard let scalar = UnicodeScalar(NSF1FunctionKey + index) else { continue }
            keys.append(SpecialKey(name: "f\(index + 1)", keyCode: keyCode, glyph: "F\(index + 1)", character: Character(scalar)))
        }
        return keys
    }()

    private var specialKey: SpecialKey? { Self.specialKeys.first { $0.name == key } }

    var isFunctionKey: Bool { specialKey.map { $0.name.hasPrefix("f") && $0.name.count <= 3 && $0.name != "f" } ?? false }

    // MARK: Showing

    /// `⌃⌥⇧⌘` in the order macOS menus use, then the key.
    var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (specialKey?.glyph ?? key.uppercased())
    }

    // MARK: SwiftUI

    var keyboardShortcut: KeyboardShortcut? {
        guard let character = specialKey?.character ?? (key.count == 1 ? key.first : nil) else { return nil }
        var flags: SwiftUI.EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: flags)
    }

    // MARK: From a key press

    /// The shortcut a key press stands for, or nil for keys that can't be one (a bare modifier, a dead key).
    /// `character` is what the key types with no modifiers held.
    init?(keyCode: UInt16, character: String?, flags: NSEvent.ModifierFlags) {
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }

        if let special = Self.specialKeys.first(where: { $0.keyCode == keyCode }) {
            self.init(special.name, modifiers)
            return
        }
        guard let character = character?.lowercased(), character.count == 1, let scalar = character.unicodeScalars.first,
              !CharacterSet.whitespacesAndNewlines.contains(scalar), !CharacterSet.controlCharacters.contains(scalar),
              !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        self.init(character, modifiers)
    }

    init?(event: NSEvent) {
        // Read the key from a Latin layout, so a shortcut recorded while typing Arabic or Russian
        // is the same shortcut (and works) in every layout, as menu shortcuts do.
        let character = Self.latinCharacter(forKeyCode: event.keyCode) ?? event.characters(byApplyingModifiers: [])
        self.init(keyCode: event.keyCode, character: character, flags: event.modifierFlags)
    }

    /// What the key at `keyCode` types on the current Latin (ASCII-capable) keyboard layout.
    static func latinCharacter(forKeyCode keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}
