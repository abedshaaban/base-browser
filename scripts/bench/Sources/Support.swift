import Foundation

/// A line on standard output: the table and the progress notes.
func say(_ line: String = "") {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

/// A line on standard error: problems, and anything that shouldn't end up in a saved table.
func complain(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

/// Something that stops the benchmark, said in words the person running it can act on.
struct BenchError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Seconds on a clock that only goes forward (it doesn't jump when the wall clock is set).
func monotonicSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}

/// Waits, saying first what for when the wait is long enough to wonder about.
func wait(seconds: Double, note: String? = nil) {
    if let note, seconds >= 5 { say("    \(note) for \(Int(seconds.rounded())) s…") }
    let end = monotonicSeconds() + seconds
    while true {
        let left = end - monotonicSeconds()
        if left <= 0 { break }
        Thread.sleep(forTimeInterval: min(left, 0.25))
    }
}

/// Runs a command-line tool and returns what it printed, or nil when it couldn't be run.
func output(of tool: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(bytes: data, encoding: .utf8)
}

/// Several measurements of the same thing: every value, and the middle and the ends of them.
struct Spread: Codable {
    let values: [Double]
    let median: Double
    let low: Double
    let high: Double

    init?(_ values: [Double]) {
        guard let low = values.min(), let high = values.max() else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        self.values = values
        self.median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        self.low = low
        self.high = high
    }
}

extension Double {
    /// "12.3", with as many decimals as asked for.
    func fixed(_ decimals: Int) -> String {
        String(format: "%.\(decimals)f", self)
    }
}

extension UInt64 {
    /// A count of bytes in megabytes, as Activity Monitor counts them (1 MB = 1,048,576 bytes).
    var megabytes: Double {
        Double(self) / 1_048_576
    }
}

/// A value read from an app's Info.plist.
func infoValue(_ key: String, in app: URL) -> String? {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
          let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
    return dictionary[key] as? String
}

/// A system setting by name, as text (`sysctl -n`).
func systemValue(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    return String(cString: buffer)
}
