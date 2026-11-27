import Foundation
import Testing
@testable import Base

/// When an idle tab is put to sleep: on by default, sooner on battery.
struct TabSleepRuleTests {
    private let battery = PowerState(isOnBattery: true)
    private let lowPower = PowerState(isOnBattery: true, isLowPowerMode: true)

    private func minutes(_ count: Double) -> TimeInterval? { count * 60 }

    @Test func idleTabsSleepAfterAnHourWhenTheUserNeverChose() throws {
        let defaults = try TestSupport.makeDefaults()
        #expect(TabSleep.defaultMinutes == 60)
        #expect(TabSleep.minutes(in: defaults) == 60)
        #expect(TabSleep.delay(defaults: defaults, power: .pluggedIn) == minutes(60))
    }

    @Test func neverStaysAChoice() throws {
        let defaults = try TestSupport.makeDefaults()
        defaults.set(0, forKey: DefaultsKey.suspendAfterMinutes)
        #expect(TabSleep.minutes(in: defaults) == 0)
        #expect(TabSleep.delay(defaults: defaults, power: .pluggedIn) == nil)
        // Battery shortens a time; it doesn't turn "Never" into one.
        #expect(TabSleep.delay(defaults: defaults, power: lowPower) == nil)
    }

    @Test func aTimeTheUserChoseIsKept() throws {
        let defaults = try TestSupport.makeDefaults()
        defaults.set(15, forKey: DefaultsKey.suspendAfterMinutes)
        #expect(TabSleep.delay(defaults: defaults, power: .pluggedIn) == minutes(15))
        // As a launch argument (`-suspendAfterMinutes 30`) the number arrives as text.
        defaults.set("30", forKey: DefaultsKey.suspendAfterMinutes)
        #expect(TabSleep.minutes(in: defaults) == 30)
    }

    @Test func onBatteryATabSleepsAfterAQuarterOfTheTime() {
        #expect(TabSleep.delay(minutes: 60, power: battery, soonerOnBattery: true) == minutes(15))
        #expect(TabSleep.delay(minutes: 30, power: battery, soonerOnBattery: true) == minutes(7.5))
        #expect(TabSleep.delay(minutes: 60, power: .pluggedIn, soonerOnBattery: true) == minutes(60))
    }

    @Test func lowPowerModeHalvesThatAgain() {
        #expect(TabSleep.delay(minutes: 60, power: lowPower, soonerOnBattery: true) == minutes(7.5))
        // Low Power Mode is the user asking to save energy, with or without the adapter.
        #expect(TabSleep.delay(minutes: 60, power: PowerState(isLowPowerMode: true), soonerOnBattery: true) == minutes(7.5))
    }

    @Test func theShortenedTimeIsNeverUnderFiveMinutes() {
        #expect(TabSleep.delay(minutes: 15, power: battery, soonerOnBattery: true) == minutes(5))
        #expect(TabSleep.delay(minutes: 30, power: lowPower, soonerOnBattery: true) == minutes(5))
        #expect(TabSleep.delay(minutes: 5, power: lowPower, soonerOnBattery: true) == minutes(5))
        // The floor doesn't make a tab wait longer than the user asked for.
        #expect(TabSleep.delay(minutes: 2, power: battery, soonerOnBattery: true) == minutes(2))
    }

    @Test func sleepingSoonerOnBatteryIsOnUntilTurnedOff() throws {
        let defaults = try TestSupport.makeDefaults()
        #expect(TabSleep.isSoonerOnBattery(in: defaults))
        #expect(TabSleep.delay(defaults: defaults, power: battery) == minutes(15))
        defaults.set(false, forKey: DefaultsKey.suspendSoonerOnBattery)
        #expect(!TabSleep.isSoonerOnBattery(in: defaults))
        #expect(TabSleep.delay(defaults: defaults, power: battery) == minutes(60))
        #expect(TabSleep.delay(defaults: defaults, power: lowPower) == minutes(60))
    }

    @Test func macOSCanBeAskedHowTheMacIsPowered() {
        // Whatever the answer on this Mac, asking must not fail; the rules above take it from there.
        let power = PowerState.current
        #expect(power == PowerState(isOnBattery: power.isOnBattery, isLowPowerMode: power.isLowPowerMode))
    }
}

/// The maintenance pass: which tabs it puts to sleep, and which it leaves alone so nothing the
/// user made is lost. Tabs get a page that never loads (Chromium doesn't run under tests).
struct TabSleepMaintenanceTests {
    private let store = TestSupport.makeStore()
    private let defaults: UserDefaults
    private let idle: Tab

    init() throws {
        defaults = try TestSupport.makeDefaults()
        // Archiving is another matter; it only takes part where a test turns it on.
        defaults.set(0, forKey: DefaultsKey.archiveAfterHours)
        let tabs = try TestSupport.openTabs(["https://idle.test/", "https://selected.test/"], in: store)
        idle = tabs[0]
        tabs.forEach { TestSupport.wake($0) }
    }

    private func runMaintenance(afterMinutes minutes: Double, power: PowerState = .pluggedIn) {
        store.runMaintenance(now: Date.now.addingTimeInterval(minutes * 60), defaults: defaults, power: power)
    }

    @Test func anIdleTabSleepsAfterAnHourByDefault() {
        runMaintenance(afterMinutes: 59)
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 61)
        #expect(idle.isSuspended)
        // It is still there, and loads again when selected.
        #expect(store.activeSpace.tabs.contains { $0 === idle })
    }

    @Test func theTabInFrontNeverSleeps() throws {
        runMaintenance(afterMinutes: 1000)
        #expect(try #require(store.selectedTab).isSuspended == false)
    }

    @Test func idleTimeStartsWhenATabIsLeft() throws {
        let front = try #require(store.selectedTab)
        // Two hours with the same tab in front, then a look at another one.
        runMaintenance(afterMinutes: 120)
        store.select(idle)
        runMaintenance(afterMinutes: 121)
        #expect(!front.isSuspended)
        runMaintenance(afterMinutes: 179)
        #expect(!front.isSuspended)
        runMaintenance(afterMinutes: 181)
        #expect(front.isSuspended)
    }

    @Test func neverMeansNever() {
        defaults.set(0, forKey: DefaultsKey.suspendAfterMinutes)
        runMaintenance(afterMinutes: 100_000, power: PowerState(isOnBattery: true, isLowPowerMode: true))
        #expect(!idle.isSuspended)
    }

    @Test func aChosenTimeIsUsedInsteadOfTheDefault() {
        defaults.set(5, forKey: DefaultsKey.suspendAfterMinutes)
        runMaintenance(afterMinutes: 4)
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 6)
        #expect(idle.isSuspended)
    }

    @Test func onBatteryAnIdleTabSleepsSooner() {
        runMaintenance(afterMinutes: 16)
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 14, power: PowerState(isOnBattery: true))
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 16, power: PowerState(isOnBattery: true))
        #expect(idle.isSuspended)
    }

    @Test func inLowPowerModeItSleepsSoonerStill() {
        runMaintenance(afterMinutes: 8, power: PowerState(isOnBattery: true))
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 8, power: PowerState(isOnBattery: true, isLowPowerMode: true))
        #expect(idle.isSuspended)
    }

    @Test func batteryChangesNothingOnceTheUserTurnedThatOff() {
        defaults.set(false, forKey: DefaultsKey.suspendSoonerOnBattery)
        runMaintenance(afterMinutes: 59, power: PowerState(isOnBattery: true, isLowPowerMode: true))
        #expect(!idle.isSuspended)
        runMaintenance(afterMinutes: 61, power: PowerState(isOnBattery: true, isLowPowerMode: true))
        #expect(idle.isSuspended)
    }

    // MARK: Never losing work

    @Test func aTabTheUserTypedInIsNotPutToSleep() {
        idle.noteInput()
        runMaintenance(afterMinutes: 1000, power: PowerState(isOnBattery: true, isLowPowerMode: true))
        #expect(!idle.isSuspended)
        #expect(idle.hasUnsentInput)
    }

    @Test func aTabTheUserTypedInIsNotArchivedEither() {
        defaults.set(12, forKey: DefaultsKey.archiveAfterHours)
        idle.noteInput()
        runMaintenance(afterMinutes: 13 * 60)
        #expect(store.activeSpace.tabs.contains { $0 === idle })
        #expect(!idle.isSuspended)
        // Once there is nothing typed in it, it goes like any other tab left that long.
        idle.documentArrived(fromHistory: false)
        runMaintenance(afterMinutes: 13 * 60)
        #expect(!store.activeSpace.tabs.contains { $0 === idle })
    }

    @Test func aNewDocumentStartsWithNothingTyped() {
        idle.noteInput()
        // The form was sent, or the user went somewhere else in that tab.
        idle.documentArrived(fromHistory: false)
        #expect(!idle.hasUnsentInput)
        runMaintenance(afterMinutes: 61)
        #expect(idle.isSuspended)
    }

    @Test func goingBackToAPageBringsWhatWasTypedBackWithIt() {
        idle.noteInput()
        idle.documentArrived(fromHistory: false)
        // Back: Chromium fills the form in again, so the text is on screen once more.
        idle.documentArrived(fromHistory: true)
        #expect(idle.hasUnsentInput)
        runMaintenance(afterMinutes: 61)
        #expect(!idle.isSuspended)
    }

    @Test func goingBackWithNothingEverTypedKeepsNothing() {
        idle.documentArrived(fromHistory: false)
        idle.documentArrived(fromHistory: true)
        #expect(!idle.hasUnsentInput)
        runMaintenance(afterMinutes: 61)
        #expect(idle.isSuspended)
    }

    @Test func aTabWithoutAPageHasNothingTyped() throws {
        let unloaded = try TestSupport.openTabs(["https://unloaded.test/"], in: store)[0]
        unloaded.noteInput()
        #expect(!unloaded.hasUnsentInput)
    }

    @Test func aPageThatIsGoneTakesItsInputWithIt() {
        idle.noteInput()
        idle.suspend()
        #expect(!idle.hasUnsentInput)
        // The page it gets next starts clean, also when reached with Back.
        TestSupport.wake(idle)
        idle.documentArrived(fromHistory: true)
        #expect(!idle.hasUnsentInput)

        idle.noteInput()
        idle.didCrash()
        #expect(!idle.hasUnsentInput)
    }

    @Test func aTabWithTheDeveloperToolsOpenIsNotPutToSleep() throws {
        let page = try #require(idle.page)
        // What the page reports when its tools open and close.
        page.devToolsHandler?(true)
        runMaintenance(afterMinutes: 61)
        #expect(!idle.isSuspended)
        page.devToolsHandler?(false)
        runMaintenance(afterMinutes: 61)
        #expect(idle.isSuspended)
    }

    // MARK: What counts as typing

    @Test func typingInAFieldIsReportedByThePage() throws {
        let page = try #require(idle.page)
        let delegate = try #require(page.delegate)
        // A letter with the keyboard outside any field: a site's shortcut, or scrolling.
        delegate.chromiumPage?(page, didPressKey: 0x4A, command: false, inEditableField: false)
        #expect(!idle.hasUnsentInput)
        delegate.chromiumPage?(page, didPressKey: 0x4A, command: false, inEditableField: true)
        #expect(idle.hasUnsentInput)
    }

    @Test func anEditMadeWithoutAKeyIsReportedToo() throws {
        let page = try #require(idle.page)
        // A checkbox, dictation, a drop, Paste from the menu: the page's process or the menu says so.
        page.delegate?.chromiumPageDidReceiveInput?(page)
        #expect(idle.hasUnsentInput)
    }

    @Test func keysThatChangeTextCountAndOthersDoNot() {
        func isEdit(_ keyCode: Int, command: Bool = false, inField: Bool = true) -> Bool {
            EditingKey.isEdit(keyCode: keyCode, command: command, inEditableField: inField)
        }
        // Letters, space, Return, ⌫ and forward delete.
        for key in [0x41, 0x20, 0x0D, 0x08, 0x2E] { #expect(isEdit(key)) }
        // ⌘V, ⌘X, ⌘Z, ⌘⌫, and ⌘B as an editor's own command.
        for key in [0x56, 0x58, 0x5A, 0x08, 0x42] { #expect(isEdit(key, command: true)) }
        // ⌘C, ⌘A, ⌘F, ⌘R, ⌘L, ⌘T, ⌘1 leave the text as it was.
        for key in [0x43, 0x41, 0x46, 0x52, 0x4C, 0x54, 0x31] { #expect(!isEdit(key, command: true)) }
        // Tab, ⇧, Esc, the arrows, Page Down, F5.
        for key in [0x09, 0x10, 0x1B, 0x25, 0x26, 0x27, 0x28, 0x22, 0x74] { #expect(!isEdit(key)) }
        // Outside a field nothing counts…
        for key in [0x41, 0x20, 0x08] { #expect(!isEdit(key, inField: false)) }
        #expect(!isEdit(0x56, command: true, inField: false))
        // …except a key an input method is composing text with.
        #expect(isEdit(0xE5, inField: false))
    }
}
