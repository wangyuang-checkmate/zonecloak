import Darwin
import Foundation

/// Which app a process works for, when it is not the app's child: WebKit's page and network
/// processes are started by launchd for Safari and for every app with a web view, so a freeze that
/// stops an app's process tree leaves them running (experiment E2-freeze-webkit).
///
/// Two ways are measured by experiment W1 before either is relied on:
/// - the resource coalition: `proc_pidinfo` flavor PROC_PIDCOALITIONINFO (20) fills
///   `struct proc_pidcoalitioninfo { uint64_t coalition_id[COALITION_NUM_TYPES (2)]; uint64_t
///   reserved1, reserved2, reserved3; }` (XNU bsd/sys/proc_info_private.h; the kernel answers it for
///   any process, without the same-user check: bsd/kern/proc_info.c);
/// - `responsibility_get_pid_responsible_for_pid`, a function of the system library that is not
///   in the SDK: looked up at run time, absent means unknown [需核实→W1].
public enum ProcessCoalitions {
    static let coalitionFlavor: Int32 = 20

    public static func ids(pid: Int32) -> (resource: UInt64, jetsam: UInt64)? {
        var buffer = [UInt64](repeating: 0, count: 5)
        let size = Int32(buffer.count * MemoryLayout<UInt64>.size)
        let got = buffer.withUnsafeMutableBytes { proc_pidinfo(pid, coalitionFlavor, 0, $0.baseAddress, size) }
        guard got == size else { return nil }
        return (buffer[0], buffer[1])
    }

    public static func responsiblePid(_ pid: Int32) -> Int32? {
        typealias Function = @convention(c) (Int32) -> Int32
        // RTLD_DEFAULT is ((void *)-2) on macOS: search every loaded image.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        let answer = unsafeBitCast(symbol, to: Function.self)(pid)
        return answer > 0 ? answer : nil
    }

    /// The process's name as the kernel keeps it (up to 32 bytes).
    public static func name(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        return length > 0 ? String(cString: buffer) : ""
    }

    /// Parent and owner, from `sysctl {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid}` (any process).
    public static func parentAndOwner(pid: Int32) -> (parent: Int32, uid: UInt32)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return (info.kp_eproc.e_ppid, info.kp_eproc.e_ucred.cr_uid)
    }

    public static func allPids() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let listed = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return listed > 0 ? Array(pids.prefix(Int(listed))).filter { $0 > 0 } : []
    }
}
