import Foundation
import IOKit.ps

/// How the Mac is powered, as far as putting idle tabs to sleep cares.
struct PowerState: Equatable {
    /// Running off its own battery rather than a power adapter.
    var isOnBattery = false
    /// The user asked macOS to save energy (System Settings → Battery → Low Power Mode).
    var isLowPowerMode = false

    static let pluggedIn = PowerState()

    /// What macOS says right now. A Mac that can't say what powers it counts as plugged in:
    /// tabs are then kept for the time the user chose, never less.
    static var current: PowerState {
        PowerState(isOnBattery: providingPowerSource() == kIOPSBatteryPowerValue, isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// "AC Power", "Battery Power" or "UPS Power"; nil when macOS didn't answer.
    private static func providingPowerSource() -> String? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        return IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
    }
}

/// When an idle tab's page is put away to free its memory (the tab stays and loads again when
/// selected). The time comes from Settings → General; these are the rules around it, kept in one
/// place so the picker there and the maintenance pass can't disagree.
enum TabSleep {
    /// Minutes a tab has to sit unused when the user never chose: on by default, as in Chrome's
    /// Memory Saver, and long enough that a tab left for a meeting or lunch is still there after.
    static let defaultMinutes = 60
    /// Sleeping sooner on battery is on until the user turns it off.
    static let isSoonerOnBatteryByDefault = true
    /// On battery a tab sleeps after this much of the chosen time, and after this much in Low Power
    /// Mode, where the user has asked the whole Mac to use less.
    static let batteryShare = 0.25
    static let lowPowerShare = 0.125
    /// Never sooner than this, however the time is shortened: a tab that sleeps while the user
    /// goes back and forth between two pages gets loaded over and over, which costs more energy
    /// than keeping it.
    static let shortestDelay: TimeInterval = 5 * 60

    /// The minutes chosen in Settings: 0 for "Never", the default when nothing was chosen.
    static func minutes(in defaults: UserDefaults) -> Int {
        guard defaults.object(forKey: DefaultsKey.suspendAfterMinutes) != nil else { return defaultMinutes }
        return max(0, defaults.integer(forKey: DefaultsKey.suspendAfterMinutes))
    }

    /// Whether running on battery shortens the time.
    static func isSoonerOnBattery(in defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: DefaultsKey.suspendSoonerOnBattery) != nil else { return isSoonerOnBatteryByDefault }
        return defaults.bool(forKey: DefaultsKey.suspendSoonerOnBattery)
    }

    /// How long a tab has to be idle before it sleeps, or nil for never.
    static func delay(minutes: Int, power: PowerState, soonerOnBattery: Bool) -> TimeInterval? {
        guard minutes > 0 else { return nil }
        let chosen = TimeInterval(minutes) * 60
        guard soonerOnBattery, power.isOnBattery || power.isLowPowerMode else { return chosen }
        let share = power.isLowPowerMode ? lowPowerShare : batteryShare
        // The floor never makes a tab wait longer than the user asked for.
        return min(chosen, max(shortestDelay, chosen * share))
    }

    static func delay(defaults: UserDefaults, power: PowerState) -> TimeInterval? {
        delay(minutes: minutes(in: defaults), power: power, soonerOnBattery: isSoonerOnBattery(in: defaults))
    }
}
