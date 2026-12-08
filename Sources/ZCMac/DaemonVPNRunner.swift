import Darwin
import Foundation
import ZCCore

/// Runs the tool of a VPN with its own daemon (0.4.0), as the agent's own user. Only what the
/// portable side hands out is run (`DaemonVPNCommand.invocation`: the catalogued path, where only
/// root can have put it, with the catalogue's fixed arguments): the path and every folder above it
/// are looked at again right before each run, nothing the user typed reaches the command line,
/// there is no shell and no environment, standard input is the null device, the tool is killed at
/// its time limit or when it prints more than its cap, and only a run that ended by itself with
/// status 0 counts. Blocking: never on the main thread.
///
/// Privacy: while the VPN is not connected, the status names this Mac's own public address. Its
/// bytes go to the parser (`DaemonVPNProbe.observe`) and nowhere else: they are not logged, kept,
/// shown or put in any report.
public enum DaemonVPNRunner {
    /// One path as `lstat` sees it (a final link is not followed): what `ClientIdentity.isRootInstalled`
    /// asks for every component.
    public static func stat(_ path: String) -> FileOwnership? {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileOwnership(uid: info.st_uid, mode: UInt32(info.st_mode), isSymbolicLink: (info.st_mode & S_IFMT) == S_IFLNK)
    }

    /// The tool's standard output, or `nil`: not started, killed at the time limit, more than the
    /// cap, ended by a signal or with another status than 0.
    public static func run(_ invocation: DaemonVPNInvocation) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        // [unverified] An empty dictionary gives the tool an empty environment (not this process's):
        // check on CI that the tool still reaches its daemon this way (api-mullvad: all four commands).
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        let pid = process.processIdentifier
        let stopped = Mark()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            stopped.raise()
            kill(pid, SIGKILL)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + invocation.timeout, execute: watchdog)
        let reader = pipe.fileHandleForReading
        var output = Data()
        var tooMuch = false
        while true {
            guard let chunk = try? reader.read(upToCount: 4096), !chunk.isEmpty else { break }
            output.append(chunk)
            if output.count > invocation.outputCap {
                // Not read to its end: what is past the cap is nobody's business.
                tooMuch = true
                stopped.raise()
                if process.isRunning { kill(pid, SIGKILL) }
                break
            }
        }
        watchdog.cancel()
        if ended.wait(timeout: .now() + 2) == .timedOut {
            kill(pid, SIGKILL)
            _ = ended.wait(timeout: .now() + 2)
        }
        try? reader.close()
        // The status is read only once the system has taken note of the end.
        guard !tooMuch, !stopped.isRaised, !process.isRunning, process.terminationStatus == 0 else { return nil }
        return output
    }

    /// Runs one kind of command of this client, when it may be run at all.
    static func output(_ kind: DaemonVPNCommand.Kind, of client: DaemonVPNClient) -> Data? {
        // Looked at again right before the run: the tool and every folder above it.
        guard let invocation = DaemonVPNCommand.invocation(kind, client: client, stat: stat) else { return nil }
        return run(invocation)
    }

    /// One read of the client (`DaemonVPNProbe.reads`), in the portable side's terms. `nil` for a
    /// client that is not of this kind.
    public static func observe(_ client: KnownClient, protectedApps: [ProtectedApp]) -> DaemonVPNObservation? {
        guard let daemon = client.daemon else { return nil }
        var status: Data?
        var splitTunnel: Data?
        var lockdown: Data?
        for kind in DaemonVPNProbe.reads {
            let bytes = output(kind, of: daemon)
            if kind == .status {
                status = bytes
            } else if kind == .splitTunnel {
                splitTunnel = bytes
            } else if kind == .lockdown {
                lockdown = bytes
            }
        }
        let running = daemon.isRunning(among: ClientFacts.processes(uid: getuid()), path: { AgentProcesses.path($0) })
        // The bytes go into the parser here and are dropped with this frame.
        return DaemonVPNProbe.observe(DaemonVPNInput(clientID: client.id, daemonRunning: running, status: status,
                                                     splitTunnel: splitTunnel, lockdown: lockdown,
                                                     routeInterface: EnvironmentProbe.internetInterface(), protectedApps: protectedApps))
    }

    /// "Connect", for the catalogued client of this id: the fixed command and nothing else.
    /// `true` when the tool ended by itself with status 0.
    public static func connect(clientID: String) -> Bool {
        guard let daemon = ClientCatalog.daemonVPN(id: clientID)?.daemon else { return false }
        return output(.connect, of: daemon) != nil
    }
}

/// A mark raised on one thread and read on another.
private final class Mark: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }

    var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
    }
}
