import Darwin
import Foundation
import ZCCore

/// What the kernel tells about another process: when it started, who its parent is, and the
/// arguments and environment it was started with (as far as the kernel lets this process see them).
public enum ProcProbe {

    /// Parent pid and start time, from `sysctl {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid}`.
    /// The start time is the identity of a process together with its pid, so it must always come
    /// from here and never from a second source with another resolution.
    public static func facts(pid: pid_t) -> (parent: pid_t, start: Double)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        guard started.tv_sec > 0 else { return nil }
        return (info.kp_eproc.e_ppid, Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }

    /// Whether no process has this pid any more. `NSRunningApplication.isTerminated` is not
    /// enough alone: it was seen to stay false for tens of seconds for a process that was gone
    /// (measured on macOS 27, asked from another process).
    public static func isGone(pid: pid_t) -> Bool {
        pid > 0 && kill(pid, 0) == -1 && errno == ESRCH
    }

    /// The raw `KERN_PROCARGS2` buffer of a process, or `nil` when the kernel refuses.
    public static func argumentsBuffer(pid: pid_t) -> [UInt8]? {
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

    /// One running instance as the engine wants it. `nil` when the process is already gone.
    /// - Parameter forceUnreadable: test switch that reports every environment as unreadable,
    ///   which is what System Integrity Protection does for restricted targets.
    public static func proc(pid: pid_t, bundleID: BundleID, bundlePath: String, isRegularApp: Bool,
                            forceUnreadable: Bool = false) -> Proc? {
        guard let facts = facts(pid: pid) else { return nil }
        var extraArgs: [String]?
        var environment = EnvRead.unreadable
        if let buffer = argumentsBuffer(pid: pid), let parsed = ProcArgs.parse(buffer) {
            extraArgs = parsed.extraArgs
            if !forceUnreadable { environment = parsed.environment }
        }
        return Proc(key: ProcKey(pid: pid, start: facts.start), bundleID: bundleID, bundlePath: bundlePath,
                    parentIsLaunchd: facts.parent == 1, extraArgs: extraArgs, env: environment, isRegularApp: isRegularApp)
    }
}
