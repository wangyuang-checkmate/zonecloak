import Darwin
import Foundation
import ZCCore

/// Facts about this Mac that the engine and the self-check ask for.
public enum SystemFacts {

    /// The system zone, read from where it is set: the target of the /etc/localtime symbolic link.
    /// `TimeZone.current` is never used for this: it would follow a TZ in this process's own environment.
    public static func systemZone() -> ZoneID {
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime"),
           let range = target.range(of: "/zoneinfo/") {
            let name = String(target[range.upperBound...])
            if !name.isEmpty { return name }
        }
        return TimeZone.autoupdatingCurrent.identifier
    }

    /// The build of the running system ("26A434"), from `kern.osversion`.
    public static func osBuild() -> String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }

    public static func osVersion() -> [Int] {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return [version.majorVersion, version.minorVersion, version.patchVersion]
    }

    public static func osVersionText() -> String {
        osVersion().map(String.init).joined(separator: ".")
    }

    public static func architecture() -> String {
        var info = utsname()
        guard uname(&info) == 0 else { return "" }
        return withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }

    /// When the graphical login session began. The session starts its own agents (Dock, Finder,
    /// the menu bar) right after login, so the earliest start among them is taken; any one of
    /// them being restarted later does not move it. `nil` when none is found, in which case the
    /// engine simply never applies its login-time allowance.
    public static func loginTime(agentPIDs: [pid_t]) -> Timestamp? {
        agentPIDs.compactMap { ProcProbe.facts(pid: $0)?.start }.min()
    }

    /// Runs a command-line tool and returns its exit status and combined output.
    ///
    /// The caller is blocked until the tool has ended, and nothing else runs on its thread
    /// meanwhile. `Process.waitUntilExit()` would not do: it polls the run loop while it waits
    /// (Apple's documentation says so), and then a timer, a look at the inbox or the system's
    /// quit question arrives in the middle of whatever called this: a reconciliation that has
    /// journalled a change and not made it yet, a quit that is taking things back.
    /// A tool that has not ended after `timeout` seconds is asked to end (SIGTERM), and two seconds
    /// later made to (SIGKILL): one that hangs (configd wedged under `scutil --dns`) must neither
    /// hold its caller for good nor leave a hung process behind each time it is run again (review
    /// HR-6). Its output up to then is what it gave.
    ///
    /// The tool does not get this process's environment: whatever started the app (a shell with
    /// its own PATH, locale and variables, a login session someone wrote variables into) would
    /// otherwise decide which wording the parsers are given and what else the tool picks up. It
    /// gets the system's own folders, the C locale, and the user's home folder (`toolEnvironment`).
    public static func run(_ path: String, _ arguments: [String], timeout: Double = 30) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = toolEnvironment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return (-1, "")
        }
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        // Until the tool closes its output, which it does when it ends.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        watchdog.cancel()
        // Then until the system has taken note of its end: told by the handler, or seen by
        // looking. Only a tool that still counts as running two seconds after closing its
        // output is waited for the old way, rather than not at all.
        var looks = 0
        while process.isRunning, looks < 200, ended.wait(timeout: .now() + .milliseconds(10)) == .timedOut { looks += 1 }
        if process.isRunning { process.waitUntilExit() }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// What a tool run by `run` is given in place of this process's environment.
    public static let toolEnvironment: [String: String] = [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C", "HOME": NSHomeDirectory(),
    ]

    public static func sip() -> SIPState {
        SIPState.parse(run("/usr/bin/csrutil", ["status"]).output)
    }

    /// The value of a variable in the login session's environment, or `nil` when it is not set.
    public static func sessionVariable(_ name: String) -> String? {
        let result = run("/bin/launchctl", ["getenv", name])
        return result.status == 0 && !result.output.isEmpty ? result.output : nil
    }

    public static func setSessionVariable(_ name: String, _ value: String?) -> Bool {
        let result = value.map { run("/bin/launchctl", ["setenv", name, $0]) } ?? run("/bin/launchctl", ["unsetenv", name])
        return result.status == 0
    }

    /// Whether a file carries the quarantine flag (set by browsers on what they download). An app
    /// in quarantine that was never opened makes the system ask before it starts.
    public static func isQuarantined(_ path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }
}
