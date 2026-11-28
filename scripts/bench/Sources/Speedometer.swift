import AppKit

/// Speedometer: page speed, as one score. Only when asked for, because it needs the screen.
extension Bench {
    func measureSpeedometer() {
        guard let source = URL(string: options.speedometerSource) else {
            complain("--speedometer-source isn't an address: \(options.speedometerSource)")
            return
        }
        let cache = URL(fileURLWithPath: options.cache, isDirectory: true).appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let mirror = SpeedometerMirror(source: source, cache: cache)
        server.speedometer = mirror
        let inFront = !options.speedometerBackground
        say("Speedometer (\(iterationsText) per browser)")
        let previous = NSWorkspace.shared.frontmostApplication
        if inFront {
            say("  Each browser's window will come to the FRONT and has to stay uncovered and untouched")
            say("  until its score is in: under a minute each. Don't use the Mac meanwhile. Ctrl-C stops it.")
            for left in stride(from: 10, to: 0, by: -5) {
                say("  Starting in \(left) s…")
                wait(seconds: 5)
            }
        } else {
            say("  Windows stay in the background: this only checks that a run works. The scores are NOT valid.")
        }
        for browser in browsers {
            var result = speedometerRun(browser, mirror: mirror, inFront: inFront)
            if !mirror.failedPaths.isEmpty {
                result.problems.append("\(mirror.failedPaths.count) of Speedometer's files couldn't be fetched from \(source.host ?? "its site")")
            }
            results[browser.id]?.speedometer = result
            let score = result.score.map { "\($0.fixed(1)) \(result.confidence)" } ?? "no score"
            say("  \(browser.name): \(score)\(result.isValid ? "" : "  (not valid: \(result.problems.joined(separator: "; ")))")")
            wait(seconds: 3)
        }
        // Hand the screen back to whatever was in front before.
        if inFront { previous?.activate() }
    }

    private func speedometerRun(_ browser: Browser, mirror: SpeedometerMirror, inFront: Bool) -> SpeedometerResult {
        var result = SpeedometerResult()
        result.inFront = inFront
        if !inFront { result.problems.append("the window wasn't in front") }
        let run = "speedometer-\(browser.id.rawValue)"
        mirror.run = run
        let address = "\(server.address)/speedometer/?startAutomatically=true&iterationCount=\(options.speedometerIterations)"
        do {
            let session = try launcher.launch(browser, urls: [address], inFront: inFront, windowSize: window(for: browser))
            defer { launcher.quit(session) }
            // The first time, the files come from browserbench.org as the page asks for them.
            guard server.events.wait(run: run, timeout: 120, until: { $0.contains { $0.kind == "started" } }) else {
                result.problems.append("Speedometer's page didn't load")
                return result
            }
            if let engine = server.events.all(run: run, kind: "started").first?.report["engine"] as? String, let chromium = Self.chromium(in: engine) {
                results[browser.id]?.chromium = chromium
            }
            say("  \(browser.name): running…")
            // A whole run takes under a minute on a recent Mac; one that takes many times longer has stopped somewhere.
            let patience = 180 + 120 * Double(options.speedometerIterations)
            let finished = server.events.wait(run: run, timeout: patience) { $0.contains { $0.kind == "result" } }
            guard finished, let report = server.events.all(run: run, kind: "result").first?.report else {
                result.problems.append("no score after \(Int(patience / 60)) minutes")
                return result
            }
            // While the browser is still open: what is in front of it, if anything is.
            read(report, into: &result, inFrontInstead: inFront ? Self.applicationInFront(otherThan: session.pid) : nil)
        } catch {
            result.problems.append("\(error)")
        }
        return result
    }

    private var iterationsText: String {
        options.speedometerIterations == 1 ? "1 iteration" : "\(options.speedometerIterations) iterations"
    }

    /// What the script added to Speedometer's page sent back when the run ended.
    private func read(_ report: [String: Any], into result: inout SpeedometerResult, inFrontInstead other: String?) {
        result.score = (report["mean"] as? Double) ?? Double(report["score"] as? String ?? "")
        result.confidence = report["confidence"] as? String ?? ""
        result.iterations = report["iterations"] as? Int
        result.seconds = report["seconds"] as? Double
        result.secondsWatched = report["samples"] as? Int ?? 0
        result.secondsHidden = report["hidden"] as? Int ?? 0
        result.secondsUnfocused = report["unfocused"] as? Int ?? 0
        if report["state"] as? String != "valid" || result.score == nil {
            result.problems.append("Speedometer itself reported an error")
        }
        if options.speedometerIterations != 10 {
            result.problems.append("\(iterationsText) instead of Speedometer's 10")
        }
        // A hidden page is slowed on purpose; a window that isn't the active one may have been covered.
        if result.secondsHidden > 0 {
            result.problems.append("the page was hidden for \(result.secondsHidden) of \(result.secondsWatched) s")
        } else if result.inFront, result.secondsUnfocused > 2 {
            var problem = "another window was in use for \(result.secondsUnfocused) of \(result.secondsWatched) s"
            if let other { problem += " (\(Self.describe(inFront: other)))" }
            result.problems.append(problem)
        }
    }

    /// The name of the app whose window is in front, when it isn't the browser being measured.
    /// Asked of macOS at that moment (`lsappinfo`): this tool runs no event loop, so what AppKit
    /// remembers about the front app can be out of date.
    private static func applicationInFront(otherThan pid: pid_t) -> String? {
        guard let front = output(of: "/usr/bin/lsappinfo", ["front"])?.trimmingCharacters(in: .whitespacesAndNewlines), !front.isEmpty,
              let facts = output(of: "/usr/bin/lsappinfo", ["info", "-only", "pid,name", front]) else { return nil }
        // Two lines: "pid"=123 and "LSDisplayName"="Name".
        var values: [String: String] = [:]
        for line in facts.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        guard let name = values["LSDisplayName"], !name.isEmpty, values["pid"] != String(pid) else { return nil }
        return name
    }

    /// macOS shows its own questions ("… would like to access files in your Desktop folder") from
    /// an app of this name, and they stay in front of everything until answered.
    private static func describe(inFront name: String) -> String {
        name == "UserNotificationCenter"
            ? "a question from macOS is on screen and stays in front until it is answered: answer it, then run this again"
            : "\(name) was in front"
    }
}
