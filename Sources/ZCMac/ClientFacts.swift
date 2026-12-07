import AppKit
import Darwin
import Foundation
import ZCCore

/// The facts of this Mac that client discovery needs, read as the user ZoneCloak runs as: the
/// running apps, the processes (and the command lines of this user's cores only), directory
/// listings, socket owners, and the user's own small settings files.
public enum ClientFacts {
    /// Settings files above this size are not read.
    static let fileLimit = 1 << 20

    public static func gather() -> DiscoveryFacts {
        let uid = getuid()
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return DiscoveryFacts(
            uid: uid, home: homeDirectory(), tempDirectory: temporaryDirectory(), runningBundleIDs: running,
            processes: processes(uid: uid),
            list: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
            socketOwner: socketOwner,
            read: { readFile($0, owner: uid) })
    }

    /// Finds and asks the client's control interface. Blocks for a few seconds at most: never
    /// call it on the main thread.
    public static func observe(timeout: Double = 1.5) -> (facts: DiscoveryFacts, candidates: [ClientCandidate], observation: ClientObservation) {
        let found = discover(timeout: timeout)
        return (found.facts, found.candidates, found.examination.observation)
    }

    /// `observe`, with the interface whose answer was believed. Blocking in the same way.
    public static func discover(timeout: Double = 1.5) -> (facts: DiscoveryFacts, candidates: [ClientCandidate], examination: ClientExamination) {
        let facts = gather()
        let candidates = ClientDiscovery.candidates(facts)
        return (facts, candidates, examine(running: ClientDiscovery.recognised(facts), candidates: candidates, timeout: timeout))
    }

    /// Asks the interfaces a discovery found, with what decides which core speaks for this Mac's
    /// traffic (`ClientProbe.examine`): the interface the route to the internet leaves by, and
    /// while that is a tunnel the ports on this Mac the system proxy points at. Blocking.
    public static func examine(running: [KnownClient], candidates: [ClientCandidate], timeout: Double = 1.5) -> ClientExamination {
        let tunnel = EnvironmentProbe.internetInterface().flatMap { EnvironmentParse.path(ofInterface: $0) == .tunnel ? $0 : nil }
        return ClientProbe.examine(
            running: running, candidates: candidates, tunInterface: tunnel,
            systemProxyPorts: tunnel == nil ? [] : systemProxyPorts(timeout: timeout),
            fetch: { address, path, headers in LocalHTTP.get(address, path: path, headers: headers, timeout: timeout) })
    }

    /// The ports on this Mac the system proxy points at (`ClientProbe.systemProxyPorts`). An
    /// auto-configuration script is read only when it is served on this Mac: one GET to a
    /// loopback address, as for a control interface.
    static func systemProxyPorts(timeout: Double) -> Set<Int> {
        guard let settings = EnvironmentProbe.proxySettings() else { return [] }
        var script: String?
        if let place = settings.scriptURL.flatMap({ ClientProbe.localScript(url: $0) }),
           case .success(let answer) = LocalHTTP.get(place.address, path: place.path, timeout: timeout, limit: fileLimit),
           answer.status == 200 {
            script = String(decoding: answer.body, as: UTF8.self)
        }
        return ClientProbe.systemProxyPorts(entries: settings.entries, script: script)
    }

    static func homeDirectory() -> String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            let path = String(cString: directory)
            if path.hasPrefix("/") { return path }
        }
        return NSHomeDirectory()
    }

    /// The per-user temporary directory as the system names it (what `confstr` gives clients
    /// that put their sockets there), not whatever TMPDIR says.
    static func temporaryDirectory() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        if length > 0, length <= buffer.count {
            let path = String(cString: buffer)
            if path.hasPrefix("/") { return path }
        }
        return NSTemporaryDirectory()
    }

    static func processes(uid: uid_t) -> [DiscoveryFacts.Process] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes started between the two calls.
        let room = size / MemoryLayout<kinfo_proc>.stride + 32
        var list = [kinfo_proc](repeating: kinfo_proc(), count: room)
        size = room * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &list, &size, nil, 0) == 0 else { return [] }
        let count = min(room, size / MemoryLayout<kinfo_proc>.stride)
        var found: [DiscoveryFacts.Process] = []
        for info in list.prefix(count) {
            let pid = info.kp_proc.p_pid
            guard pid > 0 else { continue }
            let owner = info.kp_eproc.e_ucred.cr_uid
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            var argv: [String]?
            if owner == uid, ClientCatalog.wantsCommandLine(processName: name),
               let buffer = ProcProbe.argumentsBuffer(pid: pid), let parsed = ProcArgs.parse(buffer) {
                argv = parsed.argv
            }
            found.append(DiscoveryFacts.Process(pid: pid, uid: owner, name: name, argv: argv))
        }
        return found
    }

    static func socketOwner(_ path: String) -> UInt32? {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK else { return nil }
        return info.st_uid
    }

    /// A regular file of this user's, opened without following a final symbolic link and
    /// without blocking on anything that is not a file.
    static func readFile(_ path: String, owner: uid_t) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == owner,
              info.st_size >= 0, info.st_size <= off_t(fileLimit) else { return nil }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= fileLimit {
            let count = read(descriptor, &chunk, chunk.count)
            if count > 0 {
                data.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                return data
            } else if errno != EINTR {
                return nil
            }
        }
        return nil
    }
}
