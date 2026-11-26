import SwiftUI

/// The keyboard shortcuts in effect: each command's default, with the user's changes on top.
/// Saved as one JSON string in UserDefaults, which the menus watch with `@AppStorage`.
nonisolated struct ShortcutMap: Equatable, Sendable {
    /// Changed shortcuts, by action id.
    private(set) var custom: [String: KeyShortcut] = [:]
    /// Actions whose shortcut the user removed.
    private(set) var removed: Set<String> = []

    nonisolated private struct Stored: Codable {
        var custom: [String: KeyShortcut]
        var removed: [String]
    }

    init() {}

    /// Unreadable or outdated data falls back to the defaults rather than failing.
    init(encoded: String) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: Data(encoded.utf8)) else { return }
        let known = Set(ShortcutAction.allCases.map(\.id))
        custom = stored.custom.filter { known.contains($0.key) }
        removed = Set(stored.removed).intersection(known)
    }

    var encoded: String {
        guard hasChanges else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try? encoder.encode(Stored(custom: custom, removed: removed.sorted()))
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    var hasChanges: Bool { !custom.isEmpty || !removed.isEmpty }

    subscript(action: ShortcutAction) -> KeyShortcut? {
        if removed.contains(action.id) { return nil }
        return custom[action.id] ?? action.defaultShortcut
    }

    func isCustomised(_ action: ShortcutAction) -> Bool {
        custom[action.id] != nil || removed.contains(action.id)
    }

    /// Gives `action` a shortcut, or none with nil. Setting it back to its default forgets the change.
    mutating func assign(_ shortcut: KeyShortcut?, to action: ShortcutAction) {
        custom[action.id] = nil
        removed.remove(action.id)
        guard shortcut != action.defaultShortcut else { return }
        if let shortcut { custom[action.id] = shortcut } else { removed.insert(action.id) }
    }

    mutating func reset(_ action: ShortcutAction) {
        assign(action.defaultShortcut, to: action)
    }

    // MARK: Checking a new shortcut

    enum Verdict: Equatable {
        case allowed
        /// Letters and symbols need ⌘, ⌃ or ⌥, or they would hijack typing.
        case needsModifier
        /// macOS or a fixed Base command owns it; the text says which.
        case reserved(String)
        /// Another command has it right now.
        case usedBy(ShortcutAction)
    }

    func verdict(for shortcut: KeyShortcut, on action: ShortcutAction) -> Verdict {
        let strong: KeyShortcut.Modifiers = [.command, .control, .option]
        if shortcut.modifiers.isDisjoint(with: strong), !shortcut.isFunctionKey { return .needsModifier }
        if let owner = Self.reserved[Self.canonical(shortcut)] { return .reserved(owner) }
        if "123456789".contains(shortcut.key) {
            if shortcut.modifiers == .command { return .reserved("used to switch to tabs 1–9") }
            if shortcut.modifiers == .control { return .reserved("used to switch to spaces 1–9") }
        }
        if let other = owner(of: shortcut, besides: action) { return .usedBy(other) }
        return .allowed
    }

    func owner(of shortcut: KeyShortcut, besides action: ShortcutAction? = nil) -> ShortcutAction? {
        let wanted = Self.canonical(shortcut)
        return ShortcutAction.allCases.first { other in
            other != action && self[other].map(Self.canonical) == wanted
        }
    }

    /// ⌘+ and ⇧⌘= are the same key press.
    private static func canonical(_ shortcut: KeyShortcut) -> KeyShortcut {
        shortcut.key == "+" ? KeyShortcut("=", shortcut.modifiers.union(.shift)) : shortcut
    }

    /// Shortcuts that belong to macOS or to menu items Base doesn't let you change.
    private static let reserved: [KeyShortcut: String] = [
        KeyShortcut("q"): "Quit",
        KeyShortcut("h"): "Hide Base",
        KeyShortcut("h", [.command, .option]): "Hide Others",
        KeyShortcut("m"): "Minimize",
        KeyShortcut("d", [.command, .option]): "showing the Dock",
        KeyShortcut(","): "Settings",
        KeyShortcut("c"): "Copy",
        KeyShortcut("v"): "Paste",
        KeyShortcut("x"): "Cut",
        KeyShortcut("a"): "Select All",
        KeyShortcut("z"): "Undo",
        KeyShortcut("z", [.command, .shift]): "Redo",
        KeyShortcut("`"): "switching windows",
        KeyShortcut("tab"): "switching apps",
        KeyShortcut("tab", [.command, .shift]): "switching apps",
        KeyShortcut("space"): "Spotlight",
        KeyShortcut("space", [.command, .option]): "Finder search",
        KeyShortcut("space", .control): "switching input sources",
        KeyShortcut("f", [.command, .control]): "Full Screen",
        KeyShortcut("q", [.command, .control]): "Lock Screen",
        KeyShortcut("escape", [.command, .option]): "Force Quit",
        KeyShortcut("3", [.command, .shift]): "screenshots",
        KeyShortcut("4", [.command, .shift]): "screenshots",
        KeyShortcut("5", [.command, .shift]): "screenshots",
    ].reduce(into: [:]) { result, entry in result[entry.key] = "used by macOS for \(entry.value)" }

    // MARK: Keys a web page never gets

    /// True for the key presses that are Base's on every page: its tab and window commands, whatever
    /// keys they have now, and the fixed ones (⌘Q, ⌘1–9, ⌃1–9…). A page gets to see, and may keep,
    /// any other key.
    func isReserved(_ shortcut: KeyShortcut) -> Bool {
        let pressed = Self.canonical(shortcut)
        if Self.alwaysReserved.contains(pressed) { return true }
        if "123456789".contains(pressed.key), pressed.modifiers == .command || pressed.modifiers == .control { return true }
        return ShortcutAction.allCases.contains { $0.belongsToBrowser && self[$0].map(Self.canonical) == pressed }
    }

    /// Menu commands with fixed keys that a page mustn't be able to block: leaving the app, the
    /// window or full screen, and getting to Settings.
    private static let alwaysReserved: Set<KeyShortcut> = [
        KeyShortcut("q"),
        KeyShortcut("h"),
        KeyShortcut("h", [.command, .option]),
        KeyShortcut("m"),
        KeyShortcut(","),
        KeyShortcut("f", [.command, .control]),
    ]
}

// MARK: Saved shortcuts

extension ShortcutMap {
    /// The saved shortcuts. Read from view bodies and tooltips, so the decoded map is kept until
    /// the saved text changes.
    @MainActor static var current: ShortcutMap {
        let encoded = UserDefaults.standard.string(forKey: DefaultsKey.keyboardShortcuts) ?? ""
        if let decoded, decoded.encoded == encoded { return decoded.map }
        let map = ShortcutMap(encoded: encoded)
        decoded = (encoded, map)
        return map
    }

    @MainActor private static var decoded: (encoded: String, map: ShortcutMap)?

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(encoded, forKey: DefaultsKey.keyboardShortcuts)
    }

    /// For `.keyboardShortcut(_:)` on a menu item.
    func keyboard(_ action: ShortcutAction) -> KeyboardShortcut? {
        self[action]?.keyboardShortcut
    }

    /// "New Tab (⌘T)" for tooltips; just the title when the command has no shortcut.
    func hint(_ title: String, _ action: ShortcutAction) -> String {
        self[action].map { "\(title) (\($0.display))" } ?? title
    }
}
