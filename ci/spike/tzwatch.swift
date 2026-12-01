import Foundation

// zcspike-tzwatch: the "counter" of the system-zone experiments (ci/spike/zone.sh, E2 and E3).
// A long-running Foundation process without AppKit, compiled on the runner with `xcrun swiftc`.
//
//   zcspike-tzwatch --out FILE --seconds N [--interval S] [--names FILE] [--tz-after-start ZONE] [--reset-after S]
//
// Writes one JSON object per line to FILE, each with "t" (seconds since 1970) and "kind":
//   start, sample, end            what Foundation and libc say now (every S seconds, default 0.5)
//   watching                      which names it registered for, and on which center
//   NSSystemTimeZoneDidChange     Foundation's notification, with what Foundation says right then
//   cf                            kCFTimeZoneSystemTimeZoneDidChangeNotification on the local CF center,
//                                 the one WebKit listens to (research 3e)
//   darwin                        a Darwin notification (com.apple.system.timezone,
//                                 SignificantTimeChangeNotification, or a name from --names) through
//                                 the CF Darwin notify center
//   distributed                   a distributed notification of one of the names from --names. Only
//                                 names asked for one by one can be observed: since macOS 10.15 an
//                                 observer of every name (nil) is not served, so a name that is not
//                                 on the list is never seen, and "none seen" says nothing about it
//   tz-set                        --tz-after-start: TZ was just put into this process's own environment
//   reset-called                  --reset-after: NSTimeZone.resetSystemTimeZone() was just called,
//                                 with what Foundation says right after it (the positive control)
//
// --tz-after-start makes a reset of Foundation's cached zone visible without any change of the system
// zone (E3, part C). The first sample fills the cache from /etc/localtime; then TZ is set inside the
// process. If Foundation looks at TZ again when it works the zone out after a reset, TimeZone.current
// turns into ZONE at the first reset and keeps the old zone for as long as nothing resets it. Whether it
// does is not assumed: --reset-after makes one copy reset the cache itself, and only if that copy shows
// ZONE afterwards can the others be read at all. (libc reads TZ on every call, so its fields follow TZ
// at once; they are not the question.)

let arguments = Array(CommandLine.arguments.dropFirst())

func value(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let outFile: UnsafeMutablePointer<FILE>? = value("--out").flatMap { fopen($0, "w") }
if outFile == nil {
    fputs("usage: zcspike-tzwatch --out FILE --seconds N [--interval S] [--names FILE] [--tz-after-start ZONE] [--reset-after S]\n", stderr)
    exit(2)
}
let seconds = Double(value("--seconds") ?? "") ?? 300
let interval = max(0.1, Double(value("--interval") ?? "") ?? 0.5)
let tzAfterStart = value("--tz-after-start")
let resetAfter = value("--reset-after").flatMap { Double($0) }
let lock = NSLock()

func emit(_ kind: String, _ fields: [String: Any] = [:]) {
    var object = fields
    object["kind"] = kind
    object["t"] = Date().timeIntervalSince1970
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return }
    guard let file = outFile else { return }
    lock.lock()
    fputs(text + "\n", file)
    fflush(file)
    lock.unlock()
}

func linkText() -> String {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")) ?? ""
}

func libcZone() -> (abbreviation: String, offset: Int) {
    var now = time(nil)
    var parts = tm()
    localtime_r(&now, &parts)
    var abbreviation = ""
    if let zone = parts.tm_zone { abbreviation = String(cString: zone) }
    return (abbreviation, Int(parts.tm_gmtoff))
}

func snapshot() -> [String: Any] {
    let current = TimeZone.current
    let libc = libcZone()
    var out: [String: Any] = [
        "current": current.identifier,
        "currentOffset": current.secondsFromGMT(),
        "autoupdating": TimeZone.autoupdatingCurrent.identifier,
        "system": NSTimeZone.system.identifier,
        "libcAbbreviation": libc.abbreviation,
        "libcOffset": libc.offset,
        "link": linkText(),
    ]
    if let tz = getenv("TZ") { out["tzEnvironment"] = String(cString: tz) }
    return out
}

func merged(_ base: [String: Any], _ extra: [String: Any]) -> [String: Any] {
    var out = base
    for (key, value) in extra { out[key] = value }
    return out
}

// Candidate names, one per line: what the script found in the binaries that change the zone
// (`strings`), plus a few names known from documentation. Anything that does not look like a
// notification name is skipped.
func candidateNames() -> [String] {
    guard let path = value("--names"), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    var seen = Set<String>()
    var names: [String] = []
    for line in text.split(separator: "\n") {
        let name = line.trimmingCharacters(in: .whitespaces)
        guard name.count >= 6, name.count <= 120, !seen.contains(name),
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }) else { continue }
        seen.insert(name)
        names.append(name)
        if names.count >= 60 { break }
    }
    return names
}

// Callbacks of the C API cannot capture anything; they only call the global emit().
let cfCallback: CFNotificationCallback = { _, _, name, _, _ in
    emit("cf", merged(snapshot(), ["name": name.map { $0.rawValue as String } ?? ""]))
}
let darwinCallback: CFNotificationCallback = { _, _, name, _, _ in
    emit("darwin", ["name": name.map { $0.rawValue as String } ?? ""])
}

let observerToken = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), UnsafeRawPointer(observerToken), cfCallback,
                                CFNotificationName.cfTimeZoneSystemTimeZoneDidChange.rawValue, nil, .deliverImmediately)
let names = candidateNames()
var darwinNames = ["com.apple.system.timezone", "SignificantTimeChangeNotification"]
for name in names where !darwinNames.contains(name) { darwinNames.append(name) }
for key in darwinNames {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), UnsafeRawPointer(observerToken), darwinCallback,
                                    key as CFString, nil, .deliverImmediately)
}
var observers: [NSObjectProtocol] = []
observers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
    emit("NSSystemTimeZoneDidChange", snapshot())
})
for name in names {
    observers.append(DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name(name), object: nil, queue: .main) { note in
        emit("distributed", ["name": note.name.rawValue])
    })
}

emit("start", merged(snapshot(), ["pid": Int(getpid()), "seconds": seconds, "interval": interval]))
emit("watching", ["distributed": names, "darwin": darwinNames])
if let zone = tzAfterStart {
    setenv("TZ", zone, 1)
    emit("tz-set", snapshot())
}
var timers: [Timer] = []
timers.append(Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
    emit("sample", snapshot())
})
if let delay = resetAfter {
    timers.append(Timer.scheduledTimer(withTimeInterval: max(0.1, delay), repeats: false) { _ in
        NSTimeZone.resetSystemTimeZone()
        emit("reset-called", snapshot())
    })
}
let deadline = Date(timeIntervalSinceNow: seconds)
while Date() < deadline {
    RunLoop.main.run(until: min(deadline, Date(timeIntervalSinceNow: 1)))
}
for timer in timers { timer.invalidate() }
emit("end", snapshot())
if let file = outFile { fclose(file) }
exit(0)
