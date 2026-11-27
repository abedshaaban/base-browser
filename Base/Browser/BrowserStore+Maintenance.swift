import AppKit
import CoreAudio

/// Memory: suspending idle tabs, archiving stale ones, and giving memory back under pressure.
extension BrowserStore {
    func startMaintenance() {
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runMaintenance() }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.relieveMemoryPressure() }
        }
        source.resume()
        memoryPressure = source
    }

    /// `power` is how the Mac is powered (the tests say; otherwise macOS is asked).
    func runMaintenance(now: Date = .now, defaults: UserDefaults = .standard, power: PowerState = .current) {
        let suspendDelay = TabSleep.delay(defaults: defaults, power: power)
        let archiveHours = defaults.object(forKey: DefaultsKey.archiveAfterHours) as? Int ?? 12
        let visibleID = selectedTab?.id
        // Time the app wasn't running doesn't count: otherwise opening Base after a weekend
        // would archive nearly every tab a minute later.
        func idleTime(_ tab: Tab) -> TimeInterval { now.timeIntervalSince(max(tab.lastActiveAt, launchedAt)) }
        // The tab in front is in use for as long as it is in front. Its idle time starts when the
        // user leaves it, not when they came to it: a page read for an hour isn't an hour idle the
        // moment another tab is looked at.
        selectedTab?.lastActiveAt = now

        if let suspendDelay {
            for tab in allTabs where tab.id != visibleID && !tab.isSuspended && idleTime(tab) > suspendDelay {
                // A tab that would lose something stays as it is, however long it has been idle.
                guard !tab.holdsWork, !tab.isBusy else { continue }
                tab.suspend()
            }
        }
        // Only regular tabs are archived: favorites and pinned tabs stay until the user lets them go.
        guard archiveHours > 0 else { return }
        for space in spaces {
            // Closing a tab throws its page away like suspending does, so the same tabs are spared.
            let stale = space.tabs.filter {
                $0.id != space.selectedTabID && idleTime($0) > Double(archiveHours) * 3600 && !$0.holdsWork && !$0.isBusy
            }
            stale.forEach { close($0) }
        }
    }

    /// The system is short of memory: keep the tab in front and the few used most recently, and
    /// let go of the other pages. They reload when selected, whatever the suspend setting says.
    func relieveMemoryPressure(keeping keepCount: Int = 3) {
        let visibleID = selectedTab?.id
        let live = allTabs
            .filter { !$0.isSuspended && $0.id != visibleID && !$0.isBusy }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
        let released = live.dropFirst(keepCount)
        guard !released.isEmpty else { return }
        released.forEach { $0.suspend() }
        NSLog("Base: memory pressure, suspended \(released.count) background tabs")
    }
}

extension Tab {
    /// Holding something that goes for good with the page: text the user typed into it and hasn't
    /// sent (see "Unsent input" in Tab), the answer to a form they sent, which loading the address
    /// again doesn't bring back, or the developer tools open on it with whatever they show.
    var holdsWork: Bool { hasUnsentInput || hasDevTools || page?.showsFormResult == true }

    /// Doing something the user would notice stopping: a call, a recording, music or video with sound.
    var isBusy: Bool {
        guard let page else { return false }
        if page.isUsingCamera || page.isUsingMicrophone { return true }
        // Chromium doesn't say which page is making sound. macOS says whether Base is making
        // any, so while it is, every page that isn't muted could be the one.
        return !page.isAudioMuted && ChromiumAudio.isPlaying()
    }
}

/// Whether Chromium is sending sound to the speakers. Chromium plays every page's sound from one
/// helper process and can't be asked which page it comes from, so the answer is for Base as a whole:
/// macOS knows, for each process, whether it has sound going out.
enum ChromiumAudio {
    private static var lastAnswer = false
    private static var lastCheck: TimeInterval = -.infinity

    /// When macOS can't be asked the answer is yes: a tab is never suspended on a guess.
    static func isPlaying() -> Bool {
        // Without Chromium (the unit tests) there is no page that could be making sound.
        guard ChromiumRuntime.isRunning else { return false }
        // One look serves a whole pass over the tabs.
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastCheck < 1 { return lastAnswer }
        lastCheck = now
        lastAnswer = outputIsRunning() ?? true
        return lastAnswer
    }

    /// True when Base or one of its helper processes has sound going out. Nil when Core Audio
    /// didn't answer.
    private static func outputIsRunning() -> Bool? {
        guard let processes = audioProcesses() else { return nil }
        let ownID = getpid()
        for process in processes {
            guard let running = number(of: process, kAudioProcessPropertyIsRunningOutput), running != 0,
                  let processID = number(of: process, kAudioProcessPropertyPID) else { continue }
            if processID == ownID || parent(of: processID) == ownID { return true }
        }
        return false
    }

    /// Core Audio's entry for every process that has anything to do with sound.
    private static func audioProcesses() -> [AudioObjectID]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// A property Core Audio keeps as a 32-bit number (a yes/no, a process number).
    private static func number(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Int32>.size)
        var result: Int32 = 0
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return nil }
        return result
    }

    private static func parent(of processID: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}
