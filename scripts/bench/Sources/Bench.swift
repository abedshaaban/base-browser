import AppKit

/// The benchmark itself: which browsers, in what order, and what is measured each time.
final class Bench {
    let options: Options
    let server: BenchServer
    let launcher: Launcher
    let browsers: [Browser]
    let work: URL
    var results: [BrowserID: BrowserResult] = [:]
    /// The page area each browser reported, "1113 × 804", for the notes under the table.
    private(set) var viewports: [BrowserID: String] = [:]
    private(set) var tookFocus: Set<String> = []
    private var baseViewport: CGSize?
    /// How much bigger Chrome's window is than the page inside it (its tabs and toolbar). A guess
    /// until Chrome has run once; then what was seen.
    private var chromeExtra = CGSize(width: 0, height: 87)

    /// The pages in scripts/bench/pages that are opened together. The first is the one left showing.
    static let localPages = ["text", "app", "images", "animation"]

    init(options: Options) throws {
        self.options = options
        work = URL(fileURLWithPath: options.work, isDirectory: true)
        var browsers: [Browser] = []
        if options.only != "chrome" { browsers.append(try Browser.base(at: URL(fileURLWithPath: options.baseApp))) }
        if options.only != "base" { browsers.append(try Browser.chrome(at: URL(fileURLWithPath: options.chromeApp))) }
        self.browsers = browsers
        server = try BenchServer(pages: URL(fileURLWithPath: options.pages, isDirectory: true))
        launcher = Launcher(work: work, pidFile: URL(fileURLWithPath: options.pidFile))
        launcher.chromeArguments = options.chromeArguments
        for browser in browsers { results[browser.id] = BrowserResult(name: browser.name, version: browser.version) }
    }

    func run() throws -> BenchReport {
        try server.start()
        defer {
            launcher.quitAll()
            server.stop()
        }
        let system = SystemInfo.current()
        measureLaunches()
        measurePages()
        // Arc is only looked at, and only if the person has it open.
        let arc = options.runs > 0 ? Bystander.arc() : nil
        if options.speedometer { measureSpeedometer() }
        return BenchReport(
            date: ISO8601DateFormatter().string(from: Date()), system: system, options: options,
            pages: options.sites.isEmpty ? Self.localPages : options.sites,
            browsers: browsers.compactMap { results[$0.id] }, arc: arc, notes: Notes(bench: self, system: system).lines
        )
    }

    // MARK: Launch

    private func measureLaunches() {
        guard options.launchRuns > 0 else { return }
        say("Launch: \(options.launchRuns) per browser, timed until the first page has loaded")
        for browser in browsers { results[browser.id]?.launch = LaunchResult() }
        for index in 0..<options.launchRuns {
            // Taking turns, and swapping who goes first, spreads whatever else the Mac is doing
            // over both. Base goes first the first time: Chrome's window is then sized to match.
            let order = index.isMultiple(of: 2) ? browsers : browsers.reversed()
            for browser in order {
                if let seconds = timeLaunch(browser, index: index) {
                    results[browser.id]?.launch?.add(seconds)
                    say("  \(browser.name) \(index + 1)/\(options.launchRuns): \(seconds.fixed(2)) s")
                } else {
                    results[browser.id]?.launch?.failed += 1
                }
                wait(seconds: 2)
            }
        }
    }

    private func timeLaunch(_ browser: Browser, index: Int) -> Double? {
        let run = "launch-\(browser.id.rawValue)-\(index)"
        do {
            let session = try launcher.launch(
                browser, urls: ["\(server.address)/pages/launch.html?run=\(run)"], inFront: false, windowSize: window(for: browser)
            )
            defer { launcher.quit(session) }
            guard server.events.wait(run: run, timeout: 60, until: { $0.contains { $0.kind == "load" } }),
                  let loaded = server.events.all(run: run, kind: "load").first else {
                complain("  \(browser.name): the page didn't load within a minute; this launch isn't counted.")
                return nil
            }
            _ = server.events.wait(run: run, timeout: 3) { $0.contains { $0.kind == "engine" } }
            learn(from: session, run: run)
            return loaded.at - session.asked
        } catch {
            complain("  \(error)")
            return nil
        }
    }

    // MARK: Memory and idle cost

    private func measurePages() {
        guard options.runs > 0 else { return }
        let count = options.sites.isEmpty ? Self.localPages.count : options.sites.count
        let each = Int(options.settleSeconds + options.idleSeconds) + 10
        say("Memory and idle: \(count) pages, \(options.runs) per browser, about \(each) s each")
        for browser in browsers { results[browser.id]?.pages = PagesResult() }
        for index in 0..<options.runs {
            // Taking turns at going first, as for the launches.
            for browser in index.isMultiple(of: 2) ? browsers : browsers.reversed() {
                say("  \(browser.name) \(index + 1)/\(options.runs)")
                if let run = pagesRun(browser, index: index) {
                    results[browser.id]?.pages?.add(run)
                    let cpu = "\(run.cpuSecondsPerMinute.fixed(2)) s of CPU a minute"
                    say("    \(run.megabytesSettled.fixed(0)) MB in \(run.settled.count) processes, \(cpu)")
                } else {
                    results[browser.id]?.pages?.failed += 1
                }
                wait(seconds: 3)
            }
        }
    }

    /// The addresses to open, in the order that leaves the same page showing in both browsers:
    /// Base shows the page opened last, Chrome the one named first.
    private func pageURLs(for browser: Browser, run: String) -> [String] {
        let pages = options.sites.isEmpty ? Self.localPages.map { "\(server.address)/pages/\($0).html?run=\(run)" } : options.sites
        guard browser.id == .base, let front = pages.first else { return pages }
        return Array(pages.dropFirst()) + [front]
    }

    private func pagesRun(_ browser: Browser, index: Int) -> PagesRun? {
        let run = "pages-\(browser.id.rawValue)-\(index)"
        do {
            let session = try launcher.launch(browser, urls: pageURLs(for: browser, run: run), inFront: false, windowSize: window(for: browser))
            defer { launcher.quit(session) }
            let loading = waitForPages(session, run: run)
            wait(seconds: options.settleSeconds, note: "letting the pages settle")
            guard Processes.isAlive(session.pid) else {
                complain("    \(browser.name) quit by itself before it could be measured; this run isn't counted.")
                return nil
            }
            let settled = Processes.snapshot(root: session.pid)
            let sampler = PowerSampler(seconds: options.idleSeconds, file: work.appendingPathComponent("top-\(run).txt"))
            sampler.start()
            wait(seconds: options.idleSeconds, note: "measuring idle cost")
            let afterIdle = Processes.snapshot(root: session.pid)
            let power = sampler.finish(pids: Set((settled.processes + afterIdle.processes).map(\.pid)))
            learn(from: session, run: run)
            let visible = server.events.all(run: run, kind: "state").filter { $0.fields["vis"] == "visible" }.map(\.page)
            return PagesRun(
                pagesExpected: options.sites.isEmpty ? Self.localPages.count : options.sites.count,
                pagesLoaded: loading.loaded, secondsToLoad: loading.seconds, settled: settled, afterIdle: afterIdle,
                idle: Usage(from: settled, to: afterIdle), topPower: power,
                pagesSayingVisible: Self.localPages.filter(visible.contains), viewport: viewports[browser.id]
            )
        } catch {
            complain("    \(error)")
            return nil
        }
    }

    /// Waits until every page has said it loaded. Other people's sites can't say so: they get a
    /// fixed 20 seconds.
    private func waitForPages(_ session: Session, run: String) -> (loaded: Int?, seconds: Double?) {
        guard options.sites.isEmpty else {
            wait(seconds: 20, note: "letting the sites load")
            return (nil, nil)
        }
        let expected = Set(Self.localPages)
        let complete = server.events.wait(run: run, timeout: 90) { events in
            expected.isSubset(of: Set(events.filter { $0.kind == "load" }.map(\.page)))
        }
        let loads = server.events.all(run: run, kind: "load")
        let loaded = Set(loads.map(\.page))
        if !complete {
            let missing = expected.subtracting(loaded).sorted().joined(separator: ", ")
            complain("    \(session.browser.name) didn't load every page within 90 s (missing: \(missing)). Its figures are for fewer pages.")
        }
        let last = loads.map(\.at).max()
        return (loaded.count, complete ? last.map { $0 - session.asked } : nil)
    }

    // MARK: What the pages say about the browser

    /// Chrome's window, sized so that the page inside it is as big as the page inside Base's.
    /// Base's own window isn't resized: its size is a setting shared with the person's everyday Base.
    func window(for browser: Browser) -> CGSize? {
        guard browser.id == .chrome else { return nil }
        guard let baseViewport else { return CGSize(width: 1280, height: 820) }
        return CGSize(width: baseViewport.width + chromeExtra.width, height: baseViewport.height + chromeExtra.height)
    }

    /// Takes what the pages of a run reported: the Chromium version, and how big the page area is.
    func learn(from session: Session, run: String) {
        let events = server.events.all(run: run)
        let id = session.browser.id
        if let engine = events.last(where: { $0.kind == "engine" })?.fields["engine"], let chromium = Self.chromium(in: engine) {
            results[id]?.chromium = chromium
        }
        if !session.application.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == session.pid {
            tookFocus.insert(session.browser.name)
        }
        guard let sized = events.last(where: { $0.fields["w"] != nil }),
              let width = Double(sized.fields["w"] ?? ""), let height = Double(sized.fields["h"] ?? "") else { return }
        viewports[id] = "\(Int(width)) × \(Int(height))"
        switch id {
        case .base:
            baseViewport = CGSize(width: width, height: height)
        case .chrome:
            guard let asked = session.windowSize else { return }
            let extra = CGSize(width: asked.width - width, height: asked.height - height)
            if (0...200).contains(extra.width), (0...300).contains(extra.height) { chromeExtra = extra }
        }
    }

    /// "158.0.8127.89" from "Not.A/Brand/24.0.0.0;Chromium/158.0.8127.89", or from a user agent.
    static func chromium(in text: String) -> String? {
        for prefix in ["Chromium/", "Chrome/"] {
            guard let range = text.range(of: prefix) else { continue }
            return String(text[range.upperBound...].prefix { $0.isNumber || $0 == "." })
        }
        return nil
    }
}
