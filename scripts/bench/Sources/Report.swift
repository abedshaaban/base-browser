import Foundation

/// The sentences under the table: how the figures were taken, and where the comparison isn't even.
struct Notes {
    let bench: Bench
    let system: SystemInfo

    var lines: [String] {
        var lines = ["Each browser ran on a new, empty profile in a temporary folder. The profiles you use weren't read or changed."]
        lines += launchNotes + pagesNotes + speedometerNotes
        if !bench.tookFocus.isEmpty {
            lines.append("\(bench.tookFocus.sorted().joined(separator: " and ")) came to the front although started in the background.")
        }
        if system.loadAverage > Double(ProcessInfo.processInfo.activeProcessorCount) / 2 {
            lines.append("The Mac was busy with other work (load \(system.loadAverage.fixed(1))): times and CPU figures are noisier than on a quiet machine.")
        }
        if system.power != "mains" || system.lowPowerMode {
            let mode = system.lowPowerMode ? " in Low Power Mode" : ""
            lines.append("The Mac was on \(system.power) power\(mode): macOS holds processors back, so times are longer.")
        }
        return lines
    }

    private var launchNotes: [String] {
        guard bench.options.launchRuns > 0 else { return [] }
        return [
            "Launch is from asking macOS to start the browser until a small page on this Mac has loaded. "
                + "Files can't be dropped from memory without sudo, so only the first launch of each is near a cold start; the rest are warm.",
        ]
    }

    private var pagesNotes: [String] {
        guard bench.options.runs > 0 else { return [] }
        var lines = [
            "Memory is physical footprint (the Memory column of Activity Monitor) added up over the browser and every helper it started. "
                + "What the system holds for a browser elsewhere (the window server, graphics drivers) isn't counted, for either.",
            "CPU time and energy come from each process's own counters. 'Energy (top)' is top's POWER column averaged over the period; "
                + "'power' is the processor energy macOS charged to the processes. Neither includes the screen.",
        ]
        if !bench.options.sites.isEmpty {
            lines.append("Real sites were opened: they change from visit to visit, so these figures can't be repeated exactly.")
        }
        let sizes = bench.browsers.compactMap { browser in bench.viewports[browser.id].map { "\(browser.name) \($0)" } }
        if !sizes.isEmpty {
            let same = Set(bench.browsers.compactMap { bench.viewports[$0.id] }).count <= 1
            lines.append("Page area: \(sizes.joined(separator: ", ")).\(same ? "" : " They differ, so the two drew different amounts of page.")")
        }
        lines.append(
            "Base's suspending of idle tabs was off (launch argument -suspendAfterMinutes 0; by default Base suspends a tab "
                + "after an hour) and Chrome's Memory Saver was as a new profile has it; it lets tabs go only after far longer than a run. \(rendererCounts)"
        )
        lines += visibilityNotes
        if bench.browsers.contains(where: { $0.id == .chrome }) {
            lines.append(
                "Chrome does housekeeping on a new profile (component updates and the like) that Base has no part for; it is in Chrome's idle figures."
            )
        }
        lines.append("Both windows were opened behind your own. With a window in front and a page animating, idle cost is higher for both.")
        return lines
    }

    /// "Page processes before → after idle: Base 4 → 4, Chrome 4 → 4."
    private var rendererCounts: String {
        let counts = bench.browsers.compactMap { browser -> String? in
            guard let run = bench.results[browser.id]?.pages?.runs.last else { return nil }
            let dropped = run.renderersAfter < run.renderersBefore ? " (pages were let go)" : ""
            return "\(browser.name) \(run.renderersBefore) → \(run.renderersAfter)\(dropped)"
        }
        return counts.isEmpty ? "" : "Page processes before → after idle: \(counts.joined(separator: ", "))."
    }

    private var visibilityNotes: [String] {
        guard bench.options.sites.isEmpty else { return [] }
        let said = bench.browsers.compactMap { browser -> String? in
            guard let run = bench.results[browser.id]?.pages?.runs.last else { return nil }
            return "\(browser.name) \(run.pagesSayingVisible.count) of \(run.pagesExpected)"
        }
        guard !said.isEmpty else { return [] }
        return [
            "Pages that believed they were on screen 5 s after loading: \(said.joined(separator: ", ")). A browser tells the tabs behind the "
                + "one showing that they're hidden, and they then slow their timers and stop animating; a page not told so keeps working.",
        ]
    }

    private var speedometerNotes: [String] {
        guard bench.options.speedometer else { return [] }
        return [
            "Speedometer's files come from \(bench.options.speedometerSource) and are served from this Mac, with one script added "
                + "that sends the score back. Loading isn't part of the score.",
        ]
    }
}

/// Text in columns: each as wide as its widest entry, the first to the left and the rest to the right.
func table(_ rows: [[String]]) -> [String] {
    let columns = rows.map(\.count).max() ?? 0
    let widths = (0..<columns).map { column in rows.map { $0.count > column ? $0[column].count : 0 }.max() ?? 0 }
    return rows.map { row in
        let cells = row.enumerated().map { column, cell in
            let padding = String(repeating: " ", count: widths[column] - cell.count)
            return column == 0 ? cell + padding : padding + cell
        }
        return "  " + cells.joined(separator: "   ")
    }
}

/// A long sentence broken into lines of at most `width` characters, the later ones indented.
func wrapped(_ text: String, width: Int = 96) -> [String] {
    var lines: [String] = []
    var line = "  -"
    for word in text.split(separator: " ") {
        if line.count + word.count + 1 > width {
            lines.append(line)
            line = "   "
        }
        line += " " + word
    }
    return lines + [line]
}

extension BenchReport {
    /// The report as the person sees it.
    var text: [String] {
        var lines = ["", "\(browsers.map(\.name).joined(separator: " and ")) on this Mac, \(localDate)"]
        let state = "\(system.power) power, load \(system.loadAverage.fixed(1))"
        var facts = [["Mac", "\(system.model), \(system.chip), \(system.memoryGB) GB, macOS \(system.macOS), \(state)"]]
        // The Chromium version is what the test pages reported; with only other sites opened, nobody said.
        facts += browsers.map { [$0.name, $0.version + ($0.chromium.map { ", on Chromium \($0)" } ?? "")] }
        lines += facts.map { "  \($0[0].padding(toLength: 8, withPad: " ", startingAt: 0))\($0[1])" }
        lines += launchText + memoryText + idleText + speedometerText
        lines += ["", "NOTES"] + notes.flatMap { wrapped($0) }
        return lines
    }

    /// "2026-11-27 22:08", in the Mac's own time zone (the file keeps the date with its zone).
    private var localDate: String {
        guard let moment = ISO8601DateFormatter().date(from: date) else { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: moment)
    }

    private func count(_ number: Int, _ one: String, _ many: String? = nil) -> String {
        "\(number) \(number == 1 ? one : many ?? one + "s")"
    }

    private func range(_ spread: Spread, _ decimals: Int, _ unit: String) -> String {
        spread.values.count > 1 ? "\(spread.low.fixed(decimals)) – \(spread.high.fixed(decimals))\(unit)" : "one run"
    }

    private var launchText: [String] {
        let measured = browsers.filter { $0.launch?.spread != nil }
        guard !measured.isEmpty else { return [] }
        var rows = [["", "median", "range", "first launch"]]
        for browser in measured {
            guard let launch = browser.launch, let spread = launch.spread else { continue }
            let failed = launch.failed > 0 ? "  (\(launch.failed) failed)" : ""
            rows.append([browser.name, "\(spread.median.fixed(2)) s", range(spread, 2, " s"), "\((launch.seconds.first ?? 0).fixed(2)) s\(failed)"])
        }
        return ["", "LAUNCH  to the first page loaded, \(count(options.launchRuns, "launch", "launches")) each, new profile every time"] + table(rows)
    }

    private var memoryText: [String] {
        let measured = browsers.filter { $0.pages?.memory != nil }
        guard !measured.isEmpty else { return [] }
        var rows = [["", "memory", "range", "processes", "after idle"]]
        for browser in measured {
            guard let pages = browser.pages, let memory = pages.memory, let after = pages.memoryAfterIdle, let processes = pages.processes else { continue }
            rows.append([browser.name, "\(memory.median.fixed(0)) MB", range(memory, 0, " MB"), processes.median.fixed(0), "\(after.median.fixed(0)) MB"])
        }
        if let arc { rows.append(["\(arc.name) *", "\(arc.megabytes.fixed(0)) MB", "", String(arc.processes), ""]) }
        let heading = "MEMORY  \(count(pages.count, "page")) open, \(options.settleSeconds.fixed(0)) s after they loaded, \(count(options.runs, "run")) each"
        var lines = ["", heading] + table(rows)
        if let arc { lines.append("  * \(arc.name) \(arc.version), \(arc.note).") }
        return lines + memoryByKind
    }

    /// Where each browser's memory was in its last run: megabytes, and how many processes.
    private var memoryByKind: [String] {
        let kinds = [
            ("browser", "app itself"), ("gpu", "graphics"), ("renderer", "pages"), ("extension", "extensions"), ("utility", "services"), ("other", "other"),
        ]
        var rows = [["  of which"] + kinds.map(\.1)]
        for browser in browsers {
            guard let totals = browser.pages?.runs.last?.settled.byKind else { continue }
            rows.append(["  " + browser.name] + kinds.map { kind in
                guard let total = totals[kind.0] else { return "–" }
                return "\(total.megabytes.fixed(0)) MB" + (total.count > 1 ? " in \(total.count)" : "")
            })
        }
        return rows.count > 1 ? [""] + table(rows) : []
    }

    private var idleText: [String] {
        let measured = browsers.filter { $0.pages?.cpuSecondsPerMinute != nil }
        guard !measured.isEmpty else { return [] }
        var rows = [["", "CPU per minute", "range", "of one core", "wake-ups/s", "energy (top)", "power"]]
        for browser in measured {
            guard let pages = browser.pages, let cpu = pages.cpuSecondsPerMinute, let wakeups = pages.wakeupsPerSecond,
                  let power = pages.milliwatts else { continue }
            rows.append([
                browser.name, "\(cpu.median.fixed(2)) s", range(cpu, 2, " s"), "\((cpu.median / 60 * 100).fixed(1)) %",
                wakeups.median.fixed(0), pages.topPower.map { $0.median.fixed(1) } ?? "n/a", "\(power.median.fixed(0)) mW",
            ])
        }
        return ["", "IDLE  the same pages left alone for \(options.idleSeconds.fixed(0)) s, \(count(options.runs, "run")) each"] + table(rows)
    }

    private var speedometerText: [String] {
        let measured = browsers.filter { $0.speedometer != nil }
        guard !measured.isEmpty else { return [] }
        var rows = [["", "score", "", ""]]
        for browser in measured {
            guard let result = browser.speedometer else { continue }
            let verdict = result.isValid ? "valid" : "NOT VALID: " + result.problems.joined(separator: "; ")
            rows.append([browser.name, result.score.map { $0.fixed(1) } ?? "none", result.confidence, verdict])
        }
        // The verdict can be long: it reads better left-aligned, after the table's own columns.
        let lines = table(rows.map { Array($0.prefix(3)) })
        let verdicts = rows.map { $0[3] }
        return ["", "SPEEDOMETER 3.1  higher is better"] + zip(lines, verdicts).map { $0 + ($1.isEmpty ? "" : "   " + $1) }
    }
}
