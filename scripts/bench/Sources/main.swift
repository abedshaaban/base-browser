// Compares Base with Google Chrome on this Mac. Run through scripts/bench/bench.sh ('make bench'),
// which builds this tool, gives it a temporary folder, and cleans up whatever it leaves behind.

import AppKit

/// Runs the benchmark and returns the exit code.
func benchmark() -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--help") || arguments.contains("-h") {
        say(Options.usage)
        return 0
    }
    do {
        let options = try Options(arguments: arguments)
        let bench = try Bench(options: options)
        let report = try bench.run()
        report.text.forEach { say($0) }

        let stamp = report.date.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
        let file = URL(fileURLWithPath: options.output.isEmpty ? "build/bench/results-\(stamp).json" : options.output)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(report).write(to: file, options: .atomic)
        say("")
        say("Every run, in full: \(file.path)")
        // Nothing measured at all is a failure; a browser that failed one run of several is in the table.
        let measured = report.browsers.contains { $0.launch?.spread != nil || $0.pages?.memory != nil || $0.speedometer?.score != nil }
        return measured ? 0 : 1
    } catch {
        complain("\(error)")
        return 1
    }
}

// Told to stop (the wrapper script does this on Ctrl-C): end the `top` that may be running and go.
// The browsers are the wrapper's to stop; it knows them by the temporary folder they carry.
let stopSignals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler {
        if let top = PowerSampler.running, top.isRunning { top.terminate() }
        exit(128 + number)
    }
    source.resume()
    return source
}

// Starting apps goes through AppKit, which wants the main thread's run loop turning; the benchmark
// itself waits a lot, so it gets a thread of its own.
Thread.detachNewThread {
    exit(benchmark())
}
RunLoop.main.run()
