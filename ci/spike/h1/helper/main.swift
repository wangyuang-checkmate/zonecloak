import Foundation

// H1 helper (experiment only, never shipped). A root LaunchDaemon installed the legacy way: binary and
// plist owned by root, `launchctl bootstrap system`. It vends three Mach services:
//
//   <label>.conn  NSXPCConnection.setCodeSigningRequirement(_:) on every new connection, built from
//                 the pin file as it is at that moment (a new pin applies without a restart);
//   <label>.lsnr  NSXPCListener.setConnectionCodeSigningRequirement(_:), set at start, and set again on
//                 the running listener on SIGHUP (whether that takes effect is what H1-5 measures);
//   <label>.open  no code requirement at all: the positive control of the exec race (H1-7), which
//                 shows whether a message whose sender has exec'd in the meantime is processed at all.
//
// All three require the peer's effective uid to be the uid of the user who installed it. Pin and uid
// come from files only root can have written. Every decision goes to <state>/helper.log (root only);
// nothing goes to the unified log.
//
// Scaffolding that must not go into the 0.3.0 helper: the .open service, the second gate, the
// accept-delay hold and the SIGHUP re-pin.
//
// Arguments (from the launchd plist): --state DIR --label LABEL

func option(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let stateDirectory = option("--state") ?? "/Library/Application Support/zcspike.h1"
let label = option("--label") ?? "zcspike.h1"

/// The helper's own record: one line per event, in a file created 0600 inside a 0700 directory.
final class Journal {
    private let lock = NSLock()
    private let path: String

    init(path: String) {
        self.path = path
    }

    func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n"
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { return }
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBufferPointer { buffer in write(descriptor, buffer.baseAddress, buffer.count) }
        close(descriptor)
    }
}

let journal = Journal(path: stateDirectory + "/helper.log")

/// The text of a file in the state directory, provided only root can have written it: a regular file
/// owned by root that neither group nor others may write. Anything else counts as absent.
func rootOnlyText(_ name: String) -> String? {
    let path = stateDirectory + "/" + name
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    let mode = UInt32(info.st_mode)
    guard info.st_uid == 0, (mode & 0o170000) == 0o100000, (mode & 0o022) == 0 else { return nil }
    return try? String(contentsOfFile: path, encoding: .utf8)
}

/// The pinned client's cdhash: exactly 40 lowercase hex digits, or nothing.
func pinnedCDHash() -> String? {
    guard let text = rootOnlyText("pin") else { return nil }
    let hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = Set("0123456789abcdef")
    guard hex.count == 40, hex.allSatisfy({ digits.contains($0) }) else { return nil }
    return hex
}

/// The uid of the user who installed the helper.
func installingUser() -> uid_t? {
    guard let text = rootOnlyText("uid") else { return nil }
    return uid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Test hook for the exec race: how long a new connection is held before anything else is done with it,
/// so that its first message is looked at after the sender has had time to exec. Absent means no delay.
func acceptDelay() -> useconds_t {
    guard let text = rootOnlyText("accept-delay-ms"),
          let milliseconds = UInt32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          milliseconds <= 2000 else { return 0 }
    return useconds_t(milliseconds) * 1000
}

/// Built here from 40 checked hex digits, so it can never be malformed (a malformed requirement is a
/// fatal error in Swift).
func requirement(_ cdhash: String) -> String {
    return "cdhash H\"\(cdhash)\""
}

/// A tag as the client sent it, cut down to characters that are safe in the journal.
func clean(_ text: String) -> String {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    return String(text.filter { allowed.contains($0) }.prefix(64))
}

/// The exported object: the one call there is.
final class Answer: NSObject, ZCH1Protocol {
    private let service: String
    private let allowed: uid_t

    init(service: String, allowed: uid_t) {
        self.service = service
        self.allowed = allowed
        super.init()
    }

    func hello(_ tag: String, withReply reply: @escaping (String) -> Void) {
        let connection = NSXPCConnection.current()
        let pid = connection?.processIdentifier ?? -1
        let euid = connection?.effectiveUserIdentifier ?? uid_t.max
        let mark = clean(tag)
        // The uid was checked when the connection was accepted; it is checked again at the call.
        guard euid == allowed else {
            journal.append("REFUSE-AT-CALL service=\(service) pid=\(pid) euid=\(euid) tag=\(mark)")
            connection?.invalidate()
            return
        }
        journal.append("ACCEPT service=\(service) pid=\(pid) euid=\(euid) tag=\(mark)")
        reply("ok service=\(service) helper-euid=\(geteuid()) peer-pid=\(pid) peer-euid=\(euid) tag=\(mark)")
    }
}

enum GateKind {
    case perConnection, listener, open
}

/// Decides about each new connection to one of the three services.
final class Gate: NSObject, NSXPCListenerDelegate {
    private let service: String
    private let kind: GateKind

    init(service: String, kind: GateKind) {
        self.service = service
        self.kind = kind
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let service = self.service
        let pid = connection.processIdentifier
        let euid = connection.effectiveUserIdentifier
        journal.append("CONNECT service=\(service) pid=\(pid) euid=\(euid)")
        // The hold comes first: nothing about this connection has been checked or set yet while the
        // sender may exec (the order that favours the attacker in H1-7).
        let delay = acceptDelay()
        if delay > 0 {
            journal.append("HOLD service=\(service) pid=\(pid) microseconds=\(delay)")
            usleep(delay)
            journal.append("HELD service=\(service) pid=\(pid)")
        }
        guard let allowed = installingUser() else {
            journal.append("REJECT-NO-UID service=\(service) pid=\(pid)")
            return false
        }
        guard euid == allowed else {
            journal.append("REJECT-UID service=\(service) pid=\(pid) euid=\(euid) allowed=\(allowed)")
            return false
        }
        if kind == .perConnection {
            guard let cdhash = pinnedCDHash() else {
                journal.append("REJECT-NO-PIN service=\(service) pid=\(pid)")
                return false
            }
            connection.setCodeSigningRequirement(requirement(cdhash))
            journal.append("REQUIRE service=\(service) pid=\(pid) cdhash=\(cdhash)")
        }
        connection.exportedInterface = NSXPCInterface(with: ZCH1Protocol.self)
        connection.exportedObject = Answer(service: service, allowed: allowed)
        connection.invalidationHandler = { journal.append("INVALIDATED service=\(service) pid=\(pid)") }
        connection.interruptionHandler = { journal.append("INTERRUPTED service=\(service) pid=\(pid)") }
        connection.resume()
        return true
    }
}

// launchd stops the helper with SIGTERM (bootout, kickstart -k); write that down, then go.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    journal.append("STOP signal=TERM pid=\(getpid())")
    exit(0)
}
termination.resume()

let pinAtStart = pinnedCDHash()
let userAtStart = installingUser()
journal.append("START pid=\(getpid()) euid=\(geteuid()) label=\(label) pin=\(pinAtStart ?? "none") "
               + "uid=\(userAtStart.map { String($0) } ?? "none")")

var kept: [AnyObject] = []
/// The listener whose requirement SIGHUP sets again (H1-5, 5r).
var requirementListener: NSXPCListener? = nil

// SIGHUP (root only: the helper runs as root): read the pin again and set it once more as the running
// listener's requirement. If a listener does not take a new requirement once it runs, the journal shows
// REPIN-BEGIN without REPIN-DONE, or the process ends and launchd starts it again.
signal(SIGHUP, SIG_IGN)
let repin = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
repin.setEventHandler {
    guard let cdhash = pinnedCDHash() else {
        journal.append("REPIN-NO-PIN service=\(label).lsnr")
        return
    }
    guard let listener = requirementListener else {
        journal.append("REPIN-NO-LISTENER service=\(label).lsnr")
        return
    }
    journal.append("REPIN-BEGIN service=\(label).lsnr cdhash=\(cdhash)")
    listener.setConnectionCodeSigningRequirement(requirement(cdhash))
    journal.append("REPIN-DONE service=\(label).lsnr cdhash=\(cdhash)")
}
repin.resume()

let perConnectionGate = Gate(service: label + ".conn", kind: .perConnection)
let perConnectionListener = NSXPCListener(machServiceName: label + ".conn")
perConnectionListener.delegate = perConnectionGate
perConnectionListener.resume()
kept.append(perConnectionGate)
kept.append(perConnectionListener)
journal.append("LISTEN service=\(label).conn mode=per-connection")

if let cdhash = pinAtStart {
    let listenerGate = Gate(service: label + ".lsnr", kind: .listener)
    let listener = NSXPCListener(machServiceName: label + ".lsnr")
    listener.setConnectionCodeSigningRequirement(requirement(cdhash))
    listener.delegate = listenerGate
    listener.resume()
    requirementListener = listener
    kept.append(listenerGate)
    kept.append(listener)
    journal.append("LISTEN service=\(label).lsnr mode=listener cdhash=\(cdhash)")
} else {
    journal.append("NO-LISTEN service=\(label).lsnr reason=no-valid-pin")
}

let openGate = Gate(service: label + ".open", kind: .open)
let openListener = NSXPCListener(machServiceName: label + ".open")
openListener.delegate = openGate
openListener.resume()
kept.append(openGate)
kept.append(openListener)
journal.append("LISTEN service=\(label).open mode=uid-only")

journal.append("READY objects=\(kept.count)")

dispatchMain()
