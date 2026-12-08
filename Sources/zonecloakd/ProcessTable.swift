import Darwin
import Foundation
import ZCCore
import ZCMac

/// The process table as root reads it for FreezeScope: `sysctl {CTL_KERN, KERN_PROC, KERN_PROC_ALL}`
/// for every process (pid, parent, owner, kernel name, start time: one call), `proc_pidpath` and
/// the resource coalition (`proc_pidinfo` flavor 20, W1) only for processes not seen before. A
/// process is known by its pid, its start time and its kernel name, so a reused pid is read again,
/// and so is a process that has run another program since: launchd starts an app as `xpcproxy`,
/// which then becomes the app under the same pid and start time. A path read in between named
/// xpcproxy for good, and the app was never frozen (z3 round 3, Safari on macOS 26.7).
///
/// Used on the helper's core queue only.
final class ProcessTable {
    /// What the kernel says about one process, by (pid, start, name).
    private var cache: [Int32: ProcessEntry] = [:]
    /// The pids of the last reading and their kernel names: the watcher asks only whether a new
    /// pid appeared or a known one runs another program now.
    private(set) var lastNames: [Int32: String] = [:]
    /// The real user of each process of the last reading (`ProcessEntry.uid` is the effective one):
    /// for the rule on protected apps in the owner's ~/Applications (`UserCopy.freezeUID`).
    private(set) var realUIDs: [Int32: UInt32] = [:]

    /// The whole table now. Paths and coalitions of processes seen before are kept from then.
    /// `nil` when the kernel's list could not be had: never an empty table, which would read as
    /// "every process is gone" and drop the records of the processes the helper stopped.
    func read() -> [ProcessEntry]? {
        guard let raw = ProcessTable.list() else { return nil }
        var entries: [ProcessEntry] = []
        var seen: [Int32: ProcessEntry] = [:]
        entries.reserveCapacity(raw.count)
        for process in raw {
            var entry: ProcessEntry
            if let known = cache[process.pid], known.startTime == process.start, known.name == process.name,
               ProcessTable.pathFits(known.executablePath, name: process.name) {
                entry = known
                // The parent changes when the parent exits; the owner when the process changes its
                // credentials: both are read anew.
                entry.ppid = process.ppid
                entry.uid = process.uid
                entry.name = process.name
            } else {
                entry = ProcessEntry(pid: process.pid, ppid: process.ppid, uid: process.uid, executablePath: ProcessTable.path(process.pid),
                                     name: process.name, startTime: process.start, coalition: ProcessCoalitions.ids(pid: process.pid)?.resource)
            }
            seen[process.pid] = entry
            entries.append(entry)
        }
        cache = seen
        lastNames = seen.mapValues(\.name)
        realUIDs = Dictionary(raw.map { ($0.pid, $0.realUID) }, uniquingKeysWith: { first, _ in first })
        return entries
    }

    /// Whether a process appeared since the last reading, or one runs another program now (only
    /// pids and kernel names are compared: cheap).
    func hasNewcomers() -> Bool {
        ProcessTable.list()?.contains { lastNames[$0.pid] != $0.name } ?? false
    }

    /// Whether a path read for a process can be kept: the kernel name is the start of the
    /// executable's file name (MAXCOMLEN, 16 bytes of it). A path read while the process was
    /// between two programs, or none at all, is read again next time.
    static func pathFits(_ path: String?, name: String) -> Bool {
        guard let path = path, !name.isEmpty, let last = path.split(separator: "/").last else { return false }
        return last.hasPrefix(name)
    }

    struct Raw {
        var pid: Int32
        var ppid: Int32
        var uid: UInt32
        /// The real user (the effective one is `uid`).
        var realUID: UInt32
        var name: String
        var start: Timestamp
    }

    /// Every process, from one sysctl (as ClientFacts reads it). The start time comes from the same
    /// field `ProcProbe` reads, so (pid, start) means the same everywhere. When more processes
    /// appeared between the size and the list than the room left for them (ENOMEM, a burst of
    /// forks), it asks again with more room; `nil` when it still has no list (review HS-4, HR-4).
    static func list() -> [Raw]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var listed: [kinfo_proc]?
        var size = 0
        for attempt in 0..<3 {
            size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
            let room = size / MemoryLayout<kinfo_proc>.stride + (64 << attempt) * 4
            var list = [kinfo_proc](repeating: kinfo_proc(), count: room)
            size = room * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, UInt32(mib.count), &list, &size, nil, 0) == 0 {
                listed = list
                break
            }
            guard errno == ENOMEM else { return nil }
        }
        guard let list = listed else { return nil }
        let count = min(list.count, size / MemoryLayout<kinfo_proc>.stride)
        var found: [Raw] = []
        found.reserveCapacity(count)
        for info in list.prefix(count) {
            let pid = info.kp_proc.p_pid
            guard pid > 0 else { continue }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            let started = info.kp_proc.p_un.__p_starttime
            let start = started.tv_sec > 0 ? Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000 : .nan
            // [unverified] `kp_eproc.e_pcred.p_ruid`: the real user as <sys/sysctl.h> declares it
            // in struct _pcred; CI must compile it and see a setuid program's real user here.
            found.append(Raw(pid: pid, ppid: info.kp_eproc.e_ppid, uid: info.kp_eproc.e_ucred.cr_uid,
                             realUID: info.kp_eproc.e_pcred.p_ruid, name: name, start: start))
        }
        // A list without a single process (not even launchd or the helper) is no list.
        return found.isEmpty ? nil : found
    }

    /// The executable's path (the vnode's, so a link is already resolved); `nil` when unreadable.
    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return nil }
        let path = String(cString: buffer)
        return path.hasPrefix("/") ? path : nil
    }

    // MARK: Run state

    /// `pbi_status` values (xnu bsd/sys/proc.h).
    static let stopped: UInt32 = 4      // SSTOP
    static let zombie: UInt32 = 5       // SZOMB

    struct RunState {
        var status: UInt32
        /// The effective user.
        var uid: UInt32
        /// The real user.
        var realUID: UInt32
        var start: Timestamp
    }

    /// The run state of one process (`proc_pidinfo` PROC_PIDTBSDINFO); `nil` when it is gone.
    static func runState(_ pid: Int32) -> RunState? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let got = withUnsafeMutableBytes(of: &info) { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0.baseAddress, size) }
        guard got == size else { return nil }
        // [unverified] `pbi_ruid`: the real user in struct proc_bsdinfo (<sys/proc_info.h>).
        return RunState(status: info.pbi_status, uid: info.pbi_uid, realUID: info.pbi_ruid,
                        start: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Whether the process with this pid and start time no longer runs: stopped, a zombie (it
    /// exited while its parent is stopped; no signal reaches it), or gone.
    static func isHeld(_ pid: Int32, start: Timestamp) -> Bool {
        guard let state = runState(pid), state.start == start else { return true }
        return state.status == stopped || state.status == zombie
    }

    /// SIGSTOP or SIGCONT to one process, never to pid 1 or below (kill reads 0 and negative pids
    /// as process groups, -1 as every process). Only to the process that holds the pid with the
    /// recorded start time (a reused pid is left alone), and only while it runs as `owner`, who is
    /// not root (`FreezeSignal`). The pid could still be reused between the look and the signal;
    /// the window is a few microseconds, and a signal by audit token is not in the public SDK [需核实].
    @discardableResult
    static func signal(_ signal: Int32, pid: Int32, start: Timestamp, owner: UInt32) -> Bool {
        let state = pid > 1 ? runState(pid) : nil
        guard FreezeSignal.mayReach(pid: pid, recordedStart: start, start: state?.start, uid: state?.uid, owner: owner) else { return false }
        return kill(pid, signal) == 0
    }
}
