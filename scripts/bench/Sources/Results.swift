import Foundation

/// Launch: from asking macOS to start the browser to its first page having loaded.
struct LaunchResult: Codable {
    /// Seconds, in the order the launches were made. The first is the coldest: later ones find the
    /// browser's files already in memory.
    private(set) var seconds: [Double] = []
    private(set) var spread: Spread?
    var failed = 0

    mutating func add(_ value: Double) {
        seconds.append(value)
        spread = Spread(seconds)
    }
}

/// One go at "open the pages, let them settle, measure memory, measure idle cost".
struct PagesRun: Codable {
    let pagesExpected: Int
    /// Pages that reported having loaded. Nil with --sites: other people's pages can't report.
    let pagesLoaded: Int?
    let secondsToLoad: Double?
    let settled: TreeSnapshot
    let afterIdle: TreeSnapshot
    let idle: Usage
    /// The average of `top`'s POWER figure over the idle period, summed over the browser's processes.
    let topPower: Double?
    /// Pages that, five seconds after loading, believed they were on screen. A browser normally
    /// tells every tab but the one showing that it is hidden, and the page then does less.
    let pagesSayingVisible: [String]
    let viewport: String?

    var megabytesSettled: Double { settled.footprintBytes.megabytes }
    var megabytesAfterIdle: Double { afterIdle.footprintBytes.megabytes }
    var cpuSecondsPerMinute: Double { idle.seconds > 0 ? idle.cpuSeconds / idle.seconds * 60 : 0 }
    var wakeupsPerSecond: Double { idle.seconds > 0 ? Double(idle.wakeups) / idle.seconds : 0 }
    var milliwatts: Double { idle.seconds > 0 ? idle.energyJoules / idle.seconds * 1000 : 0 }
    /// Pages' own processes at the start and end of the idle period. Fewer at the end means the
    /// browser let pages go while nobody was looking.
    var renderersBefore: Int { settled.byKind["renderer"]?.count ?? 0 }
    var renderersAfter: Int { afterIdle.byKind["renderer"]?.count ?? 0 }
}

/// Every run for one browser, and the middle and the ends of each figure across them.
struct PagesResult: Codable {
    private(set) var runs: [PagesRun] = []
    var failed = 0
    /// Megabytes after settling, and again after the idle period.
    private(set) var memory: Spread?
    private(set) var memoryAfterIdle: Spread?
    private(set) var processes: Spread?
    private(set) var cpuSecondsPerMinute: Spread?
    private(set) var wakeupsPerSecond: Spread?
    private(set) var milliwatts: Spread?
    private(set) var topPower: Spread?

    mutating func add(_ run: PagesRun) {
        runs.append(run)
        memory = Spread(runs.map(\.megabytesSettled))
        memoryAfterIdle = Spread(runs.map(\.megabytesAfterIdle))
        processes = Spread(runs.map { Double($0.settled.count) })
        cpuSecondsPerMinute = Spread(runs.map(\.cpuSecondsPerMinute))
        wakeupsPerSecond = Spread(runs.map(\.wakeupsPerSecond))
        milliwatts = Spread(runs.map(\.milliwatts))
        topPower = Spread(runs.compactMap(\.topPower))
    }
}

struct SpeedometerResult: Codable {
    var score: Double?
    /// "± 2.1", as Speedometer shows it.
    var confidence = ""
    var iterations: Int?
    var seconds: Double?
    var inFront = false
    /// Seconds (of `secondsWatched`) the page was hidden, or its window wasn't the one being used.
    var secondsHidden = 0
    var secondsUnfocused = 0
    var secondsWatched = 0
    /// Why the score can't be compared with one from browserbench.org. Empty when it can.
    var problems: [String] = []
    var isValid: Bool { score != nil && problems.isEmpty }
}

struct BrowserResult: Codable {
    let name: String
    let version: String
    /// The Chromium the browser is built on, as its pages report it.
    var chromium: String?
    var launch: LaunchResult?
    var pages: PagesResult?
    var speedometer: SpeedometerResult?
}

/// Everything one benchmark run found. This is what the JSON file holds.
struct BenchReport: Codable {
    let date: String
    let system: SystemInfo
    let options: Options
    let pages: [String]
    var browsers: [BrowserResult]
    var arc: Bystander?
    var notes: [String]
}
