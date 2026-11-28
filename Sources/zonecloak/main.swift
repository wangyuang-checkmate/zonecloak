import Foundation

// Milestone 0: the smallest thing that proves the whole delivery loop. The bundle is built on a
// runner, shipped as an artifact, started through LaunchServices on another system, and reports
// what it sees. The real app replaces this file in milestone 2.
//
// It also gives the first answer to the question everything else rests on: does a time zone
// passed in the environment at launch reach libc and Foundation?

func libcZone() -> [String: Any] {
    var now = time(nil)
    var parts = tm()
    localtime_r(&now, &parts)
    var abbreviation = ""
    if let zone = parts.tm_zone { abbreviation = String(cString: zone) }
    return ["abbreviation": abbreviation, "gmtoffSeconds": Int(parts.tm_gmtoff)]
}

func hello() -> [String: Any] {
    let environment = ProcessInfo.processInfo.environment
    var seen: [String: Any] = [:]
    // Only the variables the experiments are about; never the whole environment.
    for name in ["TZ", "__XPC_TZ", "TZFILE", "ZC_HELLO"] {
        seen[name] = environment[name] ?? NSNull()
    }
    return [
        "version": Bundle.main.object(forInfoDictionaryKey: "ZCVersion") as? String ?? "",
        "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "environment": seen,
        "foundationZone": TimeZone.current.identifier,
        "foundationOffsetSeconds": TimeZone.current.secondsFromGMT(),
        "libc": libcZone(),
        "pid": Int(ProcessInfo.processInfo.processIdentifier),
        "parentPid": Int(getppid()),
        "arguments": Array(CommandLine.arguments.dropFirst()),
    ]
}

let arguments = CommandLine.arguments
if let command = arguments.dropFirst().first, command == "hello",
   let flag = arguments.firstIndex(of: "--out"), flag + 1 < arguments.count {
    do {
        let data = try JSONSerialization.data(withJSONObject: hello(), options: [.sortedKeys, .prettyPrinted])
        try data.write(to: URL(fileURLWithPath: arguments[flag + 1]), options: .atomic)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("zonecloak: \(error)\n".utf8))
        exit(1)
    }
}

FileHandle.standardError.write(Data("usage: zonecloak hello --out FILE\n".utf8))
exit(2)
