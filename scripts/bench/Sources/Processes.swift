import Darwin
import Foundation

/// What one process had used at one moment.
struct ProcessSample: Codable {
    let pid: Int32
    /// "browser" (the app itself), "renderer", "extension", "gpu", "utility" or "other".
    let kind: String
    /// Physical footprint: the figure Activity Monitor shows as Memory, and the one `footprint`
    /// and `vmmap --summary` print. Memory shared between processes is counted once, by its owner.
    let footprintBytes: UInt64
    let cpuSeconds: Double
    /// Times the process woke a sleeping processor.
    let wakeups: UInt64
    /// Energy the processor spent on the process, as macOS accounts for it.
    let energyNanojoules: UInt64
}

/// A browser and all its helper processes at one moment.
struct TreeSnapshot: Codable {
    let takenAt: Double
    let processes: [ProcessSample]

    var footprintBytes: UInt64 { processes.reduce(0) { $0 + $1.footprintBytes } }
    var count: Int { processes.count }

    /// How many processes of each kind, and their memory in megabytes.
    var byKind: [String: KindTotal] {
        var totals: [String: KindTotal] = [:]
        for process in processes {
            var total = totals[process.kind] ?? KindTotal(count: 0, megabytes: 0)
            total.count += 1
            total.megabytes += process.footprintBytes.megabytes
            totals[process.kind] = total
        }
        return totals
    }
}

struct KindTotal: Codable {
    var count: Int
    var megabytes: Double
}

/// What a browser's processes used between two snapshots.
struct Usage: Codable {
    let seconds: Double
    let cpuSeconds: Double
    let wakeups: UInt64
    let energyJoules: Double
    /// Processes that ended in between: what they used after the first snapshot isn't counted.
    let processesEnded: Int
    let processesStarted: Int

    init(from start: TreeSnapshot, to end: TreeSnapshot) {
        let before = Dictionary(start.processes.map { ($0.pid, $0) }) { first, _ in first }
        var cpu = 0.0
        var wakeups: UInt64 = 0
        var energy: UInt64 = 0
        var started = 0
        for process in end.processes {
            let earlier = before[process.pid]
            if earlier == nil { started += 1 }
            // A process number can't be handed out again inside one tree in so short a time, but
            // counters that went backwards would mean it was: such a process counts from nothing.
            let reused = (earlier?.cpuSeconds ?? 0) > process.cpuSeconds
            let base = reused ? nil : earlier
            cpu += process.cpuSeconds - (base?.cpuSeconds ?? 0)
            wakeups += process.wakeups - min(base?.wakeups ?? 0, process.wakeups)
            energy += process.energyNanojoules - min(base?.energyNanojoules ?? 0, process.energyNanojoules)
        }
        let after = Set(end.processes.map(\.pid))
        self.seconds = end.takenAt - start.takenAt
        self.cpuSeconds = cpu
        self.wakeups = wakeups
        self.energyJoules = Double(energy) / 1_000_000_000
        self.processesEnded = start.processes.filter { !after.contains($0.pid) }.count
        self.processesStarted = started
    }
}

/// Reading processes: who descends from whom, what they were started with, what they have used.
/// Everything here works for the user's own processes without sudo.
enum Processes {
    /// Every process this user can see, with its parent.
    static func parents() -> [pid_t: pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard found > 0 else { return [:] }
        var result: [pid_t: pid_t] = [:]
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        for pid in pids.prefix(Int(found)) where pid > 0 {
            var info = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size { result[pid] = pid_t(info.pbi_ppid) }
        }
        return result
    }

    /// A process and everything started by it, directly or not. The process itself comes first.
    static func tree(root: pid_t) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, parent) in parents() { children[parent, default: []].append(pid) }
        var result = [root]
        var index = 0
        while index < result.count {
            result += (children[result[index]] ?? []).sorted()
            index += 1
        }
        return result
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// The arguments a process was started with (not its environment). Nil when it has gone.
    static func arguments(of pid: pid_t) -> [String]? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let count = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        // After the count: the program's path, some zero bytes, then each argument ending in a zero.
        var position = MemoryLayout<Int32>.size
        while position < size, buffer[position] != 0 { position += 1 }
        while position < size, buffer[position] == 0 { position += 1 }
        var arguments: [String] = []
        while arguments.count < Int(count), position < size {
            var end = position
            while end < size, buffer[end] != 0 { end += 1 }
            arguments.append(String(decoding: buffer[position..<end], as: UTF8.self))
            position = end + 1
        }
        return arguments
    }

    /// True when the process was started with `token` among its arguments (as one, or inside one).
    /// Every browser the benchmark starts carries its own temporary folder there, which is how a
    /// process is known to be the benchmark's before it is measured or stopped.
    static func isOurs(_ pid: pid_t, token: String) -> Bool {
        arguments(of: pid)?.contains { $0.contains(token) } ?? false
    }

    /// What Chromium calls the process: it says so in the arguments of every helper it starts.
    static func kind(of pid: pid_t, isRoot: Bool) -> String {
        if isRoot { return "browser" }
        let arguments = arguments(of: pid) ?? []
        guard let type = arguments.first(where: { $0.hasPrefix("--type=") })?.dropFirst("--type=".count) else { return "other" }
        switch type {
        case "renderer": return arguments.contains("--extension-process") ? "extension" : "renderer"
        case "gpu-process": return "gpu"
        case "utility": return "utility"
        default: return "other"
        }
    }

    private static let timebase: Double = {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(max(info.denom, 1))
    }()

    static func sample(_ pid: pid_t, isRoot: Bool) -> ProcessSample? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard result == 0 else { return nil }
        // The kernel counts processor time in its own ticks; the timebase turns them into nanoseconds.
        let cpu = Double(info.ri_user_time + info.ri_system_time) * timebase / 1_000_000_000
        return ProcessSample(
            pid: pid, kind: kind(of: pid, isRoot: isRoot), footprintBytes: info.ri_phys_footprint, cpuSeconds: cpu,
            wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups, energyNanojoules: info.ri_energy_nj
        )
    }

    /// A browser's main process and its helpers, measured now.
    static func snapshot(root: pid_t) -> TreeSnapshot {
        let pids = tree(root: root)
        let samples = pids.compactMap { sample($0, isRoot: $0 == root) }
        return TreeSnapshot(takenAt: monotonicSeconds(), processes: samples)
    }
}

/// The "energy impact" figure `top` shows (its POWER column), averaged over a period for a set of
/// processes. `top` runs for the whole period and writes to a file; its first sample covers the
/// time since each process started and is left out.
final class PowerSampler {
    private let process = Process()
    private let file: URL
    private var started = false

    init(seconds: Double, file: URL) {
        let interval = 5
        let samples = max(2, Int(seconds) / interval + 1)
        self.file = file
        process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        process.arguments = ["-l", String(samples), "-s", String(interval), "-stats", "pid,power"]
        process.standardError = FileHandle.nullDevice
    }

    /// The `top` that is running now, if any: stopped with the tool when the tool is told to stop.
    private(set) static var running: Process?

    func start() {
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = FileHandle(forWritingAtPath: file.path) else { return }
        process.standardOutput = handle
        started = (try? process.run()) != nil
        if started { Self.running = process }
    }

    /// Waits for `top` to write its last sample and returns the average of the samples' totals for
    /// `pids`. Nil when `top` couldn't be run or gave fewer than two whole samples.
    func finish(pids: Set<Int32>) -> Double? {
        guard started else { return nil }
        let deadline = monotonicSeconds() + 8
        while process.isRunning, monotonicSeconds() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        // A sample cut short would count too little: when `top` had to be stopped, its last one goes.
        let wasCut = process.isRunning
        if wasCut { process.terminate() }
        process.waitUntilExit()
        Self.running = nil
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file) else { return nil }
        var totals = Self.totals(in: String(decoding: data, as: UTF8.self), pids: pids)
        if wasCut, !totals.isEmpty { totals.removeLast() }
        let usable = totals.dropFirst()
        guard !usable.isEmpty else { return nil }
        return usable.reduce(0, +) / Double(usable.count)
    }

    /// One total per sample: each sample is a "PID POWER" heading and a line for every process.
    static func totals(in text: String, pids: Set<Int32>) -> [Double] {
        var totals: [Double] = []
        var current: Double?
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.first == "PID" {
                if let current { totals.append(current) }
                current = 0
            } else if let sum = current, fields.count == 2,
                      let pid = Int32(fields[0].trimmingCharacters(in: CharacterSet(charactersIn: "*-+"))), let power = Double(fields[1]) {
                if pids.contains(pid) { current = sum + power }
            }
        }
        if let current { totals.append(current) }
        return totals
    }
}
