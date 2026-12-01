import AppKit
import OSLog

// ZCTraces (experiment E5, ci/spike/zone.sh): what an app can read of the traces a change of the
// system time zone, and the root helper that makes it, leave behind. Built on the runner twice
// with `xcrun swiftc`: as a plain app and signed with the App Sandbox entitlement
// (packaging/ZCProbe-sandbox.entitlements, the one the sandboxed zcprobe carries). Always started
// through LaunchServices, like zcprobe:
//
//   open -n -g ZCTraces.app --args --out FILE [--label L] [--process N] [--marker KEY]
//        [--preboot-link PATH] (--log-start S --log-end E | --log-last M) [--log-from T --log-to T]
//        [--log-marker TEXT]
//
// Writes one JSON object to FILE; a sandboxed copy, which may not write there, falls back to
// <container>/tmp/<file name>, where the script looks next. Each row says "ok" and what was read,
// or carries the error. What is published is reduced to facts that identify nothing: whether a
// thing could be read, counts, the zone names it holds. Never a listing of names, a volume
// identifier, a coordinate, a city or a line of the log. PATH (the Preboot copy, which root found)
// is only used, never written out.
//
// Kept apart from zcprobe on purpose: this file is compiled on the test runner, so a mistake in it
// costs E5 alone and never the build of the app the other experiments use.

/// lstat(2) of one path, as the kernel answers this process.
func lstatRow(_ path: String) -> [String: Any] {
    var info = stat()
    guard lstat(path, &info) == 0 else {
        return ["ok": false, "error": String(cString: strerror(errno))]
    }
    var row: [String: Any] = [
        "ok": true,
        "mode": String(info.st_mode, radix: 8),
        "uid": Int(info.st_uid),
        "ctime": Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9,
        "mtime": Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9,
        "birthtime": Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9,
    ]
    if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path),
       let range = target.range(of: "/zoneinfo/") {
        // Only the zone the link names: the part before it is the same on every Mac.
        row["zone"] = String(target[range.upperBound...])
    }
    return row
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: size + 1)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}

/// Names and pids of all processes, from `sysctl {CTL_KERN, KERN_PROC, KERN_PROC_ALL}`.
func processTable() -> (ok: Bool, error: String?, entries: [(pid: pid_t, name: String)]) {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
    var size = 0
    guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
        return (false, String(cString: strerror(errno)), [])
    }
    let stride = MemoryLayout<kinfo_proc>.stride
    var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
    size = processes.count * stride
    guard sysctl(&mib, UInt32(mib.count), &processes, &size, nil, 0) == 0 else {
        return (false, String(cString: strerror(errno)), [])
    }
    var entries: [(pid: pid_t, name: String)] = []
    for index in 0..<(size / stride) {
        var command = processes[index].kp_proc.p_comm
        let name = withUnsafeBytes(of: &command) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        entries.append((processes[index].kp_proc.p_pid, name))
    }
    return (true, nil, entries)
}

/// Whether the command line of another process can be read (`KERN_PROCARGS2`). Only the answer
/// is kept, never the arguments.
func argumentsReadable(pid: pid_t) -> [String: Any] {
    var limit: Int32 = 0
    var limitSize = MemoryLayout<Int32>.size
    var limitName: [Int32] = [CTL_KERN, KERN_ARGMAX]
    guard sysctl(&limitName, UInt32(limitName.count), &limit, &limitSize, nil, 0) == 0, limit > 0 else {
        return ["ok": false, "error": "KERN_ARGMAX: " + String(cString: strerror(errno))]
    }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = Int(limit)
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size > 0 else {
        return ["ok": false, "error": String(cString: strerror(errno))]
    }
    return ["ok": true, "bytes": size]
}

/// Runs a tool with at most `seconds`, its output in a file of this app's own temporary directory.
/// Returns the lines; the caller keeps counts, never the lines themselves.
func runTool(_ path: String, _ arguments: [String], seconds: Double) -> (row: [String: Any], lines: [String]) {
    let scratch = NSTemporaryDirectory() + "zctraces-\(UUID().uuidString).txt"
    guard FileManager.default.createFile(atPath: scratch, contents: nil),
          let handle = FileHandle(forWritingAtPath: scratch) else {
        return (["ok": false, "error": "no scratch file in this app's temporary directory"], [])
    }
    defer { try? FileManager.default.removeItem(atPath: scratch) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = handle
    process.standardError = handle
    process.standardInput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        try? handle.close()
        return (["ok": false, "error": "could not start: \(error.localizedDescription)"], [])
    }
    let deadline = Date(timeIntervalSinceNow: seconds)
    while process.isRunning && Date() < deadline { usleep(100_000) }
    var timedOut = false
    if process.isRunning {
        timedOut = true
        process.terminate()
        usleep(500_000)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    process.waitUntilExit()
    try? handle.close()
    let text = (try? String(contentsOfFile: scratch, encoding: .utf8)) ?? ""
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    return (["ok": process.terminationStatus == 0 && !timedOut, "status": Int(process.terminationStatus),
             "timedOut": timedOut, "lineCount": lines.count], lines)
}

/// A preference value reduced to its shape: whether it is there, its type, and the zones it names.
func shape(_ value: Any?) -> [String: Any] {
    guard let value = value else { return ["present": false] }
    var out: [String: Any] = ["present": true]
    if let dictionary = value as? [String: Any] {
        out["type"] = "dictionary"
        out["keys"] = dictionary.keys.sorted()
        if let zone = dictionary["TimeZoneName"] as? String { out["zone"] = zone }
    } else if let array = value as? [Any] {
        out["type"] = "array"
        out["count"] = array.count
        out["zones"] = array.compactMap { $0 as? String }.filter { $0.contains("/") }
    } else if value is String {
        out["type"] = "string"
    } else {
        out["type"] = String(describing: type(of: value))
    }
    return out
}

func anyUserValue(_ key: String, _ domain: CFString) -> Any? {
    CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
}

func fileRead(_ path: String) -> [String: Any] {
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return ["ok": true, "bytes": data.count]
    } catch {
        return ["ok": false, "error": (error as NSError).localizedDescription]
    }
}

/// A directory listing reduced to whether it worked and how many entries it had.
func listing(_ path: String) -> (row: [String: Any], names: [String]) {
    do {
        let names = try FileManager.default.contentsOfDirectory(atPath: path)
        return (["ok": true, "count": names.count], names)
    } catch {
        return (["ok": false, "error": (error as NSError).localizedDescription], [])
    }
}

/// Entries the unified log holds between two times for systemsetup, and the marker line the script
/// logged itself (logger), read through OSLogStore. Needs an admin account and the
/// com.apple.logging.local-store entitlement, which this app does not have (documented for
/// OSLogStore.local()): expected to be refused, and that is the question.
func logStoreRow(from: Date, to: Date, marker: String, seconds: Double) -> [String: Any] {
    do {
        let store = try OSLogStore.local()
        let position = store.position(date: from)
        var predicateUsed = true
        var entries: AnySequence<OSLogEntry>
        do {
            entries = try store.getEntries(at: position, matching: NSPredicate(format: "process == %@ OR process == %@", "systemsetup", "logger"))
        } catch {
            // The predicate's keys are not documented one by one: without it, the filter below does the work.
            predicateUsed = false
            entries = try store.getEntries(at: position)
        }
        let deadline = Date(timeIntervalSinceNow: seconds)
        var systemsetup = 0, markers = 0, looked = 0
        var timedOut = false
        for entry in entries {
            looked += 1
            if entry.date > to { break }
            if entry.date >= from, let fromProcess = entry as? OSLogEntryFromProcess {
                if fromProcess.process == "systemsetup" { systemsetup += 1 }
                if fromProcess.process == "logger" && !marker.isEmpty && entry.composedMessage.contains(marker) { markers += 1 }
            }
            if looked % 500 == 0 && Date() > deadline { timedOut = true; break }
        }
        return ["ok": true, "predicateUsed": predicateUsed, "entriesLookedAt": looked, "systemsetupEntries": systemsetup,
                "markerEntries": markers, "timedOut": timedOut]
    } catch {
        return ["ok": false, "error": (error as NSError).localizedDescription]
    }
}

func writeResult(_ object: [String: Any], to path: String) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) else { return }
    let target = URL(fileURLWithPath: path)
    if (try? data.write(to: target, options: .atomic)) != nil { return }
    let fallback = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp", isDirectory: true)
    try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
    try? data.write(to: fallback.appendingPathComponent(target.lastPathComponent), options: .atomic)
}

@MainActor
final class Traces: NSObject, NSApplicationDelegate {
    private let arguments: [String]

    init(arguments: [String]) {
        self.arguments = arguments
        super.init()
    }

    private func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let out = value("--out") ?? (NSTemporaryDirectory() + "zctraces.json")
        let label = value("--label") ?? ""
        let processName = value("--process") ?? ""
        var result: [String: Any] = [
            "sandboxed": ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
            "uid": Int(getuid()),
            "foundationZone": TimeZone.current.identifier,
            "startedAt": Date().timeIntervalSince1970,
        ]

        // The link itself: libc must be able to read it, so it is expected to be readable everywhere.
        result["localtime"] = lstatRow("/etc/localtime")
        result["privateLocaltime"] = lstatRow("/private/etc/localtime")

        // The copy of the zone on the Preboot volume (Apple silicon), which tzlinkd keeps in step:
        // can the app find it (a listing, the sysctl), and can it read it where root found it.
        let volumes = listing("/System/Volumes/Preboot")
        var preboot: [String: Any] = ["listing": volumes.row]
        let uuid = sysctlString("kern.apfsprebootuuid") ?? sysctlString("kern.bootuuid")
        preboot["sysctlUUIDReadable"] = uuid != nil
        if let path = value("--preboot-link"), !path.isEmpty {
            let parts = path.split(separator: "/").map(String.init)
            if let index = parts.firstIndex(of: "Preboot"), index + 1 < parts.count {
                preboot["listingHasTheVolume"] = volumes.names.contains(parts[index + 1])
                preboot["sysctlNamesTheVolume"] = uuid.map { $0 == parts[index + 1] } ?? false
            }
            preboot["link"] = lstatRow(path)
        }
        result["preboot"] = preboot

        // The city the Date & Time settings remember, in the any-user global preferences (research 4e),
        // read the two ways an app would; and a marker the script put there, when it put one.
        var keys = ["com.apple.preferences.timezone.selected_city", "com.apple.TimeZonePref.Last_Selected_City"]
        if let marker = value("--marker"), !marker.isEmpty { keys.append(marker) }
        var city: [String: Any] = [:]
        for key in keys {
            city[key] = [
                "cfpreferencesAnyUser": shape(anyUserValue(key, kCFPreferencesAnyApplication)),
                "userDefaults": shape(UserDefaults.standard.object(forKey: key)),
            ]
        }
        result["cityKeys"] = city
        result["globalPreferencesFile"] = fileRead("/Library/Preferences/.GlobalPreferences.plist")
        result["timezoneAuto"] = [
            "active": shape(anyUserValue("Active", "com.apple.timezone.auto" as CFString)),
            "file": fileRead("/Library/Preferences/com.apple.timezone.auto.plist"),
        ]
        result["timedPreferences"] = fileRead("/private/var/db/timed/Library/Preferences/com.apple.timed.plist")

        // The helper: its property list among the system's daemons, its process, its command line.
        let daemons = listing("/Library/LaunchDaemons")
        var daemonsRow = daemons.row
        daemonsRow["hasLabel"] = !label.isEmpty && daemons.names.contains("\(label).plist")
        result["launchDaemons"] = daemonsRow
        let table = processTable()
        var processes: [String: Any] = ["ok": table.ok, "count": table.entries.count]
        if let error = table.error { processes["error"] = error }
        let helper = table.entries.first { !processName.isEmpty && $0.name == processName }
        processes["hasHelper"] = helper != nil
        if let helper = helper { processes["helperArguments"] = argumentsReadable(pid: helper.pid) }
        result["processes"] = processes

        // Tools an app might run. Only counts are kept: no line of their output is written out.
        var logArguments = ["show"]
        if let start = value("--log-start"), let end = value("--log-end") {
            logArguments += ["--start", start, "--end", end]
        } else {
            logArguments += ["--last", "\(value("--log-last") ?? "30")m"]
        }
        logArguments += ["--style", "compact", "--predicate", "process == \"systemsetup\" OR process == \"logger\""]
        let marker = value("--log-marker") ?? ""
        let logShow = runTool("/usr/bin/log", logArguments, seconds: 40)
        var logRow = logShow.row
        logRow["systemsetupLines"] = logShow.lines.filter { $0.contains("systemsetup[") }.count
        logRow["markerLines"] = marker.isEmpty ? 0 : logShow.lines.filter { $0.contains(marker) }.count
        result["logShow"] = logRow
        if let from = value("--log-from").flatMap(Double.init), let to = value("--log-to").flatMap(Double.init) {
            result["osLogStore"] = logStoreRow(from: Date(timeIntervalSince1970: from), to: Date(timeIntervalSince1970: to),
                                               marker: marker, seconds: 20)
        } else {
            result["osLogStore"] = ["ok": false, "error": "no time window given"]
        }
        let ps = runTool("/bin/ps", ["-axo", "comm"], seconds: 15)
        var psRow = ps.row
        // Without root, ps cannot read a root process's arguments and prints its short name in
        // parentheses instead: "(org.zcspike.svc)" (adv_cmds ps).
        psRow["hasHelper"] = !processName.isEmpty && ps.lines.contains { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            return name == processName || name.hasSuffix("/" + processName) || name == "(\(processName))"
        }
        result["ps"] = psRow
        if !label.isEmpty {
            result["launchctlPrint"] = runTool("/bin/launchctl", ["print", "system/\(label)"], seconds: 15).row
        }
        result["finishedAt"] = Date().timeIntervalSince1970
        writeResult(result, to: out)
        exit(0)
    }
}

// Top-level code runs on the main thread; say so, so that the main-actor type above can be used.
MainActor.assumeIsolated {
    let traces = Traces(arguments: Array(CommandLine.arguments.dropFirst()))
    NSApplication.shared.delegate = traces
    _ = NSApplication.shared.setActivationPolicy(.accessory)
    // run() does not return, which also keeps the delegate alive (the application holds it weakly).
    NSApplication.shared.run()
}
