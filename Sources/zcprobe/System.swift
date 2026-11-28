import Foundation
import ZCCore

// Small wrappers around the system calls the probe needs. Nothing here keeps state.

/// Parent pid and start time of a process, from `sysctl {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid}`.
func processFacts(pid: pid_t) -> (parent: pid_t, start: Double)? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let started = info.kp_proc.p_un.__p_starttime
    return (info.kp_eproc.e_ppid, Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
}

/// The raw `KERN_PROCARGS2` buffer of a process, or `nil` when the kernel refuses.
func processArgumentsBuffer(pid: pid_t) -> [UInt8]? {
    var limit: Int32 = 0
    var limitSize = MemoryLayout<Int32>.size
    var limitName: [Int32] = [CTL_KERN, KERN_ARGMAX]
    guard sysctl(&limitName, UInt32(limitName.count), &limit, &limitSize, nil, 0) == 0, limit > 0 else { return nil }

    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = Int(limit)
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
    return Array(buffer.prefix(size))
}

/// What can be read about another process's launch: argv and the three-state environment.
func launchFacts(pid: pid_t) -> [String: Any] {
    var out: [String: Any] = ["pid": Int(pid)]
    if let facts = processFacts(pid: pid) {
        out["parentPid"] = Int(facts.parent)
        out["startTime"] = facts.start
    }
    guard let buffer = processArgumentsBuffer(pid: pid) else {
        out["environment"] = "error"
        return out
    }
    guard let parsed = ProcArgs.parse(buffer) else {
        out["environment"] = "unparsable"
        out["bytes"] = buffer.count
        return out
    }
    out["argv"] = parsed.argv
    switch parsed.environment {
    case .unreadable:
        out["environment"] = "unreadable"
    case .readable(let tz, let hasTZFILE):
        out["environment"] = "readable"
        out["TZ"] = tz ?? NSNull()
        out["__XPC_TZ"] = parsed.xpcTZ ?? NSNull()
        out["hasTZFILE"] = hasTZFILE
    }
    return out
}

/// The zone libc uses right now, by asking it to break down the current time.
func libcZone() -> [String: Any] {
    var now = time(nil)
    var parts = tm()
    localtime_r(&now, &parts)
    var abbreviation = ""
    if let zone = parts.tm_zone { abbreviation = String(cString: zone) }
    return ["abbreviation": abbreviation, "gmtoffSeconds": Int(parts.tm_gmtoff)]
}

/// Runs a command-line tool and returns its exit status and combined output.
func runTool(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (-1, "could not start \(path): \(error.localizedDescription)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

/// What this process itself sees. Only the variables the experiments are about are reported, never the whole environment.
func selfReport() -> [String: Any] {
    let environment = ProcessInfo.processInfo.environment
    var seen: [String: Any] = [:]
    for name in ["TZ", "__XPC_TZ", "TZFILE"] {
        seen[name] = environment[name] ?? NSNull()
    }
    let pid = ProcessInfo.processInfo.processIdentifier
    var out: [String: Any] = [
        "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "environment": seen,
        "environmentCount": environment.count,
        "sandboxed": environment["APP_SANDBOX_CONTAINER_ID"] != nil,
        "foundation": [
            "zone": TimeZone.current.identifier,
            "offsetSeconds": TimeZone.current.secondsFromGMT(),
            "autoupdatingZone": TimeZone.autoupdatingCurrent.identifier,
        ],
        "libc": libcZone(),
        "pid": Int(pid),
        "arguments": Array(CommandLine.arguments.dropFirst()),
    ]
    if let facts = processFacts(pid: pid) {
        out["parentPid"] = Int(facts.parent)
        out["startTime"] = facts.start
    }
    return out
}

/// Writes the result where the caller asked. A sandboxed copy of the probe cannot write outside
/// its container, so it falls back to `<container>/tmp/<file name>`, where the scripts look next.
func writeResult(_ object: [String: Any], to path: String) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) else {
        return false
    }
    let target = URL(fileURLWithPath: path)
    if (try? data.write(to: target, options: .atomic)) != nil { return true }
    let fallbackDirectory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp", isDirectory: true)
    try? FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
    let fallback = fallbackDirectory.appendingPathComponent(target.lastPathComponent)
    return (try? data.write(to: fallback, options: .atomic)) != nil
}
