import Foundation

/// What the person asked for on the command line.
struct Options: Codable {
    var baseApp = "build/Build/Products/Release/Base.app"
    var chromeApp = "/Applications/Google Chrome.app"
    /// "base", "chrome" or "both".
    var only = "both"
    var launchRuns = 5
    var runs = 3
    var settleSeconds = 30.0
    var idleSeconds = 60.0
    /// Real sites to open instead of the pages in the repository.
    var sites: [String] = []
    var speedometer = false
    var speedometerIterations = 10
    /// Runs Speedometer without bringing the window forward. Only proves the run works: a browser
    /// slows a window nobody can see, so the score means nothing.
    var speedometerBackground = false
    var speedometerSource = "https://browserbench.org/Speedometer3.1/"
    var chromeArguments: [String] = []
    var output = ""
    var work = ""
    var pidFile = ""
    var pages = ""
    var cache = "build/bench/cache"

    static let usage = """
    Compares Base with Google Chrome on this Mac: launch time, memory and idle cost with the same
    pages open, and (when asked) Speedometer. Each browser runs on a new, empty profile of its own.

    usage: make bench [ARGS="…"]      or      scripts/bench/bench.sh […]

      --quick                   a short pass to see it work: 2 launches, 1 run, 10 s settle, 15 s idle
      --launch-runs N           launches timed per browser (default 5; 0 skips the launch test)
      --runs N                  memory and idle runs per browser (default 3; 0 skips them)
      --settle SECONDS          wait after the pages have loaded before measuring memory (default 30)
      --idle SECONDS            how long idle cost is measured for (default 60)
      --sites URL,URL,…         open these sites instead of the pages in scripts/bench/pages
      --speedometer             also run Speedometer 3.1. Each browser's window comes to the front
                                and must stay uncovered and untouched for about a minute.
      --speedometer-iterations N  fewer than Speedometer's 10, for a faster, non-standard score
      --speedometer-background  run it without bringing windows forward: checks that it works,
                                the scores are not valid
      --only base|chrome        measure one browser
      --base-app PATH           Base to measure (default build/Build/Products/Release/Base.app)
      --chrome-app PATH         Chrome to measure (default /Applications/Google Chrome.app)
      --chrome-arg ARG          an extra argument for Chrome (may be repeated)
      --out FILE                where the results go as JSON (default build/bench/results-<time>.json)
      --help                    this text
    """

    /// Reads the arguments. Throws with a sentence about the one that is wrong.
    init(arguments: [String]) throws {
        var index = 0
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw BenchError("\(flag) needs a value. Try --help.") }
            return arguments[index]
        }
        func whole(_ flag: String, atLeast minimum: Int) throws -> Int {
            let text = try value(flag)
            guard let number = Int(text), number >= minimum else { throw BenchError("\(flag) needs a whole number of at least \(minimum), not '\(text)'.") }
            return number
        }
        func seconds(_ flag: String) throws -> Double {
            let text = try value(flag)
            guard let number = Double(text), number >= 0 else { throw BenchError("\(flag) needs a number of seconds, not '\(text)'.") }
            return number
        }
        let setters: [String: (inout Options, String) throws -> Void] = [
            "--quick": { options, _ in (options.launchRuns, options.runs, options.settleSeconds, options.idleSeconds) = (2, 1, 10, 15) },
            "--launch-runs": { options, flag in options.launchRuns = try whole(flag, atLeast: 0) },
            "--runs": { options, flag in options.runs = try whole(flag, atLeast: 0) },
            "--settle": { options, flag in options.settleSeconds = try seconds(flag) },
            "--idle": { options, flag in options.idleSeconds = max(try seconds(flag), 5) },
            "--sites": { options, flag in options.sites = try value(flag).split(separator: ",").map(String.init) },
            "--speedometer": { options, _ in options.speedometer = true },
            "--speedometer-iterations": { options, flag in options.speedometerIterations = try whole(flag, atLeast: 1) },
            "--speedometer-background": { options, _ in (options.speedometer, options.speedometerBackground) = (true, true) },
            "--speedometer-source": { options, flag in options.speedometerSource = try value(flag) },
            "--only": { options, flag in options.only = try value(flag) },
            "--base-app": { options, flag in options.baseApp = try value(flag) },
            "--chrome-app": { options, flag in options.chromeApp = try value(flag) },
            "--chrome-arg": { options, flag in options.chromeArguments.append(try value(flag)) },
            "--out": { options, flag in options.output = try value(flag) },
            "--work": { options, flag in options.work = try value(flag) },
            "--pid-file": { options, flag in options.pidFile = try value(flag) },
            "--pages": { options, flag in options.pages = try value(flag) },
            "--cache": { options, flag in options.cache = try value(flag) },
        ]
        while index < arguments.count {
            let flag = arguments[index]
            guard let set = setters[flag] else { throw BenchError("Unknown option '\(flag)'. Try --help.") }
            try set(&self, flag)
            index += 1
        }
        guard ["both", "base", "chrome"].contains(only) else { throw BenchError("--only takes 'base' or 'chrome', not '\(only)'.") }
        for site in sites where URL(string: site)?.scheme?.hasPrefix("http") != true {
            throw BenchError("--sites takes full addresses separated by commas (https://example.com,…); '\(site)' isn't one.")
        }
        guard !work.isEmpty, !pidFile.isEmpty, !pages.isEmpty else {
            throw BenchError("Run this through scripts/bench/bench.sh (or 'make bench'): it sets up the temporary folder and cleans up afterwards.")
        }
    }
}
