import AppKit
import SwiftUI

/// Listens for the next key press while a row in Settings → Shortcuts is being edited,
/// and saves it as that command's shortcut if nothing stands in the way.
@Observable
final class ShortcutRecorder {
    /// A shortcut the user pressed that another command already has; waits for Replace or Cancel.
    struct Conflict: Equatable {
        let action: ShortcutAction
        let shortcut: KeyShortcut
        let owner: ShortcutAction
    }

    /// The command waiting for a key press.
    private(set) var recording: ShortcutAction?
    /// Why the last key press wasn't accepted.
    private(set) var message: String?
    private(set) var conflict: Conflict?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var map: ShortcutMap {
        ShortcutMap(encoded: defaults.string(forKey: DefaultsKey.keyboardShortcuts) ?? "")
    }

    // MARK: Recording

    func toggle(_ action: ShortcutAction) {
        if recording == action { stop() } else { start(action) }
    }

    func start(_ action: ShortcutAction) {
        stop()
        conflict = nil
        recording = action
        // Seen before the menus, so pressing a shortcut that is in use records it instead of running it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, recording != nil else { return event }
            if event.type == .leftMouseDown {
                // Clicking anywhere ends the edit; the click itself still goes where it was aimed.
                DispatchQueue.main.async { [weak self] in
                    if self?.recording == action { self?.stop() }
                }
                return event
            }
            handle(keyCode: event.keyCode, shortcut: KeyShortcut(event: event), flags: event.modifierFlags)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        message = nil
    }

    /// One key press while recording. Esc cancels, Delete removes the shortcut, anything else is tried as the new one.
    func handle(keyCode: UInt16, shortcut: KeyShortcut?, flags: NSEvent.ModifierFlags) {
        guard let action = recording else { return }
        let plain = flags.isDisjoint(with: [.command, .control, .option, .shift])
        if plain, keyCode == 53 { return stop() }
        if plain, keyCode == 51 || keyCode == 117 {
            save(nil, for: action)
            return stop()
        }
        guard let shortcut else { return }

        switch map.verdict(for: shortcut, on: action) {
        case .allowed:
            save(shortcut, for: action)
            stop()
        case .needsModifier:
            message = "Hold ⌘, ⌃ or ⌥ with the key."
        case .reserved(let reason):
            message = "\(shortcut.display) is \(reason)."
        case .usedBy(let owner):
            stop()
            conflict = Conflict(action: action, shortcut: shortcut, owner: owner)
        }
    }

    // MARK: Conflicts

    /// Takes the shortcut away from the command that had it.
    func replaceConflict() {
        guard let conflict else { return }
        var map = map
        map.assign(nil, to: conflict.owner)
        map.assign(conflict.shortcut, to: conflict.action)
        map.save(to: defaults)
        self.conflict = nil
    }

    func cancelConflict() {
        conflict = nil
    }

    // MARK: Saving

    func reset(_ action: ShortcutAction) {
        stop()
        conflict = nil
        var map = map
        // The default may have been handed to another command in the meantime; that command gives it back.
        if let shortcut = action.defaultShortcut, let owner = map.owner(of: shortcut, besides: action) {
            map.assign(nil, to: owner)
        }
        map.reset(action)
        map.save(to: defaults)
    }

    func resetAll() {
        stop()
        conflict = nil
        ShortcutMap().save(to: defaults)
    }

    private func save(_ shortcut: KeyShortcut?, for action: ShortcutAction) {
        var map = map
        map.assign(shortcut, to: action)
        map.save(to: defaults)
    }
}
