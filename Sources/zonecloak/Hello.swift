import Foundation

/// `zonecloak hello --out FILE`: writes what this process sees and exits. Used by ci/smoke.sh as
/// the smallest proof that a built bundle starts through LaunchServices on a given system and
/// that a zone passed in the environment reaches libc and Foundation.
enum Hello {
    private static func libcZone() -> [String: Any] {
        var now = time(nil)
        var parts = tm()
        localtime_r(&now, &parts)
        var abbreviation = ""
        if let zone = parts.tm_zone { abbreviation = String(cString: zone) }
        return ["abbreviation": abbreviation, "gmtoffSeconds": Int(parts.tm_gmtoff)]
    }

    private static func report() -> [String: Any] {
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

    static func run(_ arguments: [String]) -> Never {
        guard let flag = arguments.firstIndex(of: "--out"), flag + 1 < arguments.count else {
            FileHandle.standardError.write(Data("usage: zonecloak hello --out FILE\n".utf8))
            exit(2)
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: report(), options: [.sortedKeys, .prettyPrinted])
            try data.write(to: URL(fileURLWithPath: arguments[flag + 1]), options: .atomic)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("zonecloak: \(error)\n".utf8))
            exit(1)
        }
    }
}
