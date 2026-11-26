import AppKit
import Foundation
import Testing
@testable import Base

/// Keyboard shortcuts: the defaults, changing them, and what is refused.
struct ShortcutMapTests {
    @Test func defaultsNeverCollide() {
        let map = ShortcutMap()
        for action in ShortcutAction.allCases {
            guard let shortcut = action.defaultShortcut else { continue }
            #expect(map.owner(of: shortcut, besides: action) == nil, "\(action) shares \(shortcut.display)")
            #expect(map.verdict(for: shortcut, on: action) == .allowed, "\(action) ships with a shortcut it would refuse")
            #expect(shortcut.keyboardShortcut != nil)
        }
    }

    @Test func everyCommandHasATitleAndUniqueID() {
        #expect(Set(ShortcutAction.allCases.map(\.id)).count == ShortcutAction.allCases.count)
        #expect(ShortcutAction.allCases.allSatisfy { !$0.title.isEmpty })
        for category in ShortcutAction.Category.allCases {
            #expect(ShortcutAction.allCases.contains { $0.category == category })
        }
    }

    @Test func changingAndRemovingShortcuts() {
        var map = ShortcutMap()
        #expect(map[.newTab] == KeyShortcut("t"))
        #expect(!map.hasChanges)

        map.assign(KeyShortcut("k", [.command, .option]), to: .newTab)
        #expect(map[.newTab]?.display == "⌥⌘K")
        #expect(map.isCustomised(.newTab))

        map.assign(nil, to: .reload)
        #expect(map[.reload] == nil)
        #expect(map.isCustomised(.reload))

        // A command that ships without a shortcut can be given one.
        map.assign(KeyShortcut("f12", []), to: .showElements)
        #expect(map[.showElements]?.display == "F12")

        map.reset(.newTab)
        map.reset(.reload)
        map.reset(.showElements)
        #expect(!map.hasChanges)
        #expect(map[.reload] == KeyShortcut("r"))
        #expect(map[.showElements] == nil)
    }

    @Test func settingTheDefaultBackIsNotAChange() {
        var map = ShortcutMap()
        map.assign(KeyShortcut("k"), to: .newTab)
        map.assign(KeyShortcut("t"), to: .newTab)
        #expect(!map.isCustomised(.newTab))
        map.assign(nil, to: .clearHistory) // has none by default
        #expect(!map.hasChanges)
        #expect(map.encoded.isEmpty)
    }

    @Test func changesSurviveSavingAndLoading() {
        var map = ShortcutMap()
        map.assign(KeyShortcut("left", [.control, .shift]), to: .back)
        map.assign(nil, to: .pinTab)
        let reloaded = ShortcutMap(encoded: map.encoded)
        #expect(reloaded == map)
        #expect(reloaded[.back]?.display == "⌃⇧←")
        #expect(reloaded[.pinTab] == nil)
        #expect(reloaded[.forward] == KeyShortcut("]"))
    }

    @Test(arguments: ["", "not json", "{}", "[1,2,3]", #"{"custom":{"newTab":{"key":"k"}},"removed":[]}"#])
    func damagedDataFallsBackToDefaults(encoded: String) {
        let map = ShortcutMap(encoded: encoded)
        #expect(!map.hasChanges)
        #expect(map[.newTab] == KeyShortcut("t"))
    }

    @Test func commandsThatNoLongerExistAreDropped() {
        let encoded = #"{"custom":{"teleport":{"key":"k","modifiers":1},"newTab":{"key":"k","modifiers":1}},"removed":["warpDrive","reload"]}"#
        let map = ShortcutMap(encoded: encoded)
        #expect(map.custom.keys.sorted() == ["newTab"])
        #expect(map.removed == ["reload"])
    }

    // MARK: What is refused

    @Test func keysWithoutAStrongModifierAreRefused() {
        let map = ShortcutMap()
        #expect(map.verdict(for: KeyShortcut("k", []), on: .newTab) == .needsModifier)
        #expect(map.verdict(for: KeyShortcut("k", .shift), on: .newTab) == .needsModifier)
        #expect(map.verdict(for: KeyShortcut("space", []), on: .newTab) == .needsModifier)
        // Function keys type nothing, so they may stand alone.
        #expect(map.verdict(for: KeyShortcut("f5", []), on: .reload) == .allowed)
        #expect(map.verdict(for: KeyShortcut("k", .control), on: .newTab) == .allowed)
    }

    @Test func systemAndFixedShortcutsAreRefused() {
        let map = ShortcutMap()
        for shortcut in [KeyShortcut("q"), KeyShortcut("c"), KeyShortcut(","), KeyShortcut("tab"), KeyShortcut("space")] {
            guard case .reserved(let reason) = map.verdict(for: shortcut, on: .newTab) else {
                Issue.record("\(shortcut.display) should be reserved")
                continue
            }
            #expect(reason.hasPrefix("used by macOS"))
        }
        #expect(map.verdict(for: KeyShortcut("3"), on: .newTab) == .reserved("used to switch to tabs 1–9"))
        #expect(map.verdict(for: KeyShortcut("3", .control), on: .newTab) == .reserved("used to switch to spaces 1–9"))
        // Other digit combinations are free.
        #expect(map.verdict(for: KeyShortcut("3", [.command, .option]), on: .newTab) == .allowed)
        #expect(map.verdict(for: KeyShortcut("0", .control), on: .newTab) == .allowed)
    }

    @Test func shortcutsInUseNameTheirOwner() {
        var map = ShortcutMap()
        #expect(map.verdict(for: KeyShortcut("r"), on: .newTab) == .usedBy(.reload))
        // A command can always keep its own.
        #expect(map.verdict(for: KeyShortcut("r"), on: .reload) == .allowed)
        // Once freed, a shortcut is available again.
        map.assign(nil, to: .reload)
        #expect(map.verdict(for: KeyShortcut("r"), on: .newTab) == .allowed)
        // ⌘+ and ⇧⌘= are the same keys.
        #expect(map.verdict(for: KeyShortcut("=", [.command, .shift]), on: .newTab) == .usedBy(.zoomIn))
    }

    @Test func tooltipsFollowTheCurrentShortcut() {
        var map = ShortcutMap()
        #expect(map.hint("New Tab", .newTab) == "New Tab (⌘T)")
        map.assign(nil, to: .newTab)
        #expect(map.hint("New Tab", .newTab) == "New Tab")
    }
}

/// Turning key presses into shortcuts, and showing them.
struct KeyShortcutTests {
    @Test(arguments: [
        (KeyShortcut("t"), "⌘T"),
        (KeyShortcut("t", [.command, .shift]), "⇧⌘T"),
        (KeyShortcut("left", [.command, .option]), "⌥⌘←"),
        (KeyShortcut("tab", [.control, .shift]), "⌃⇧⇥"),
        (KeyShortcut("[", [.control, .option, .shift, .command]), "⌃⌥⇧⌘["),
        (KeyShortcut("f12", []), "F12"),
        (KeyShortcut("space", .option), "⌥Space"),
    ])
    func displaysLikeAMenu(shortcut: KeyShortcut, expected: String) {
        #expect(shortcut.display == expected)
    }

    @Test func lettersAreStoredLowercaseWithTheirModifiers() {
        let shortcut = KeyShortcut(keyCode: 17, character: "T", flags: [.command, .shift])
        #expect(shortcut == KeyShortcut("t", [.command, .shift]))
    }

    @Test func specialKeysAreRecognisedByKeyCode() {
        #expect(KeyShortcut(keyCode: 123, character: nil, flags: [.command, .option]) == KeyShortcut("left", [.command, .option]))
        #expect(KeyShortcut(keyCode: 48, character: "\t", flags: .control) == KeyShortcut("tab", .control))
        #expect(KeyShortcut(keyCode: 111, character: nil, flags: []) == KeyShortcut("f12", []))
        #expect(KeyShortcut("f12", []).isFunctionKey)
        #expect(!KeyShortcut("f").isFunctionKey)
        #expect(!KeyShortcut("left").isFunctionKey)
    }

    @Test func irrelevantFlagsAreIgnored() {
        let shortcut = KeyShortcut(keyCode: 0, character: "a", flags: [.command, .capsLock, .numericPad, .function])
        #expect(shortcut == KeyShortcut("a"))
    }

    @Test(arguments: [nil, "", " ", "ab", "\u{F704}", "\u{7}"] as [String?])
    func keysThatTypeNothingUsableAreNotShortcuts(character: String?) {
        #expect(KeyShortcut(keyCode: 200, character: character, flags: .command) == nil)
    }

    @Test func everySpecialKeyBecomesAMenuShortcut() {
        #expect(KeyShortcut.specialKeys.count == 26)
        #expect(Set(KeyShortcut.specialKeys.map(\.keyCode)).count == 26)
        for key in KeyShortcut.specialKeys {
            #expect(KeyShortcut(key.name, .command).keyboardShortcut != nil)
        }
        #expect(KeyShortcut("no-such-key").keyboardShortcut == nil)
    }
}

/// The recorder behind Settings → Shortcuts, driven with key presses and a private defaults domain.
struct ShortcutRecorderTests {
    private let defaults: UserDefaults
    private let recorder: ShortcutRecorder

    init() throws {
        defaults = try TestSupport.makeDefaults()
        recorder = ShortcutRecorder(defaults: defaults)
    }

    private var map: ShortcutMap { ShortcutMap(encoded: defaults.string(forKey: DefaultsKey.keyboardShortcuts) ?? "") }

    private func press(_ shortcut: KeyShortcut, keyCode: UInt16 = 0) {
        var flags: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.command) { flags.insert(.command) }
        if shortcut.modifiers.contains(.shift) { flags.insert(.shift) }
        if shortcut.modifiers.contains(.option) { flags.insert(.option) }
        if shortcut.modifiers.contains(.control) { flags.insert(.control) }
        recorder.handle(keyCode: keyCode, shortcut: shortcut, flags: flags)
    }

    @Test func aFreeShortcutIsSavedAndRecordingEnds() {
        recorder.start(.newTab)
        #expect(recorder.recording == .newTab)
        press(KeyShortcut("k", [.command, .option]))
        #expect(recorder.recording == nil)
        #expect(map[.newTab] == KeyShortcut("k", [.command, .option]))
    }

    @Test func escapeCancelsAndDeleteRemoves() {
        recorder.start(.newTab)
        recorder.handle(keyCode: 53, shortcut: KeyShortcut("escape", []), flags: [])
        #expect(recorder.recording == nil)
        #expect(map[.newTab] == KeyShortcut("t"))

        recorder.start(.newTab)
        recorder.handle(keyCode: 51, shortcut: KeyShortcut("delete", []), flags: [])
        #expect(recorder.recording == nil)
        #expect(map[.newTab] == nil)
    }

    @Test func refusedKeysExplainWhyAndKeepListening() {
        recorder.start(.newTab)
        press(KeyShortcut("k", []))
        #expect(recorder.message == "Hold ⌘, ⌃ or ⌥ with the key.")
        press(KeyShortcut("q"))
        #expect(recorder.message == "⌘Q is used by macOS for Quit.")
        #expect(recorder.recording == .newTab)
        #expect(!map.hasChanges)
        recorder.stop()
        #expect(recorder.message == nil)
    }

    @Test func aShortcutInUseAsksBeforeTakingIt() {
        recorder.start(.newTab)
        press(KeyShortcut("r"))
        #expect(recorder.recording == nil)
        #expect(recorder.conflict == ShortcutRecorder.Conflict(action: .newTab, shortcut: KeyShortcut("r"), owner: .reload))
        #expect(!map.hasChanges)

        recorder.cancelConflict()
        #expect(recorder.conflict == nil)
        #expect(!map.hasChanges)

        recorder.start(.newTab)
        press(KeyShortcut("r"))
        recorder.replaceConflict()
        #expect(recorder.conflict == nil)
        #expect(map[.newTab] == KeyShortcut("r"))
        #expect(map[.reload] == nil)
    }

    @Test func restoringADefaultTakesItBackFromWhoeverHasIt() {
        recorder.start(.newTab)
        press(KeyShortcut("r"))
        recorder.replaceConflict()

        recorder.reset(.reload)
        #expect(map[.reload] == KeyShortcut("r"))
        #expect(map[.newTab] == nil)
        #expect(map.owner(of: KeyShortcut("r"), besides: .reload) == nil)

        recorder.resetAll()
        #expect(!map.hasChanges)
        #expect(map[.newTab] == KeyShortcut("t"))
    }

    @Test func keyPressesAreIgnoredWhenNothingIsBeingRecorded() {
        press(KeyShortcut("k", [.command, .option]))
        #expect(!map.hasChanges)
    }
}
