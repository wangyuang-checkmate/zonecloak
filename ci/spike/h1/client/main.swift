import Foundation
import ServiceManagement

// H1/H2 client (experiment only, never shipped). One program, several commands; each prints one JSON
// object on stdout:
//
//   call --service NAME --tag TAG [--timeout SEC] [--require-server REQUIREMENT] [--no-privileged]
//   race --service NAME --tag TAG --exec PATH   send one call, then exec PATH ("linger") in this process
//   linger --seconds N --tag TAG [--sent-at T]  stay a moment, report when it started, exit (what `race`
//                                               turns into)
//   decoy --service NAME [--seconds N]          answer every caller of NAME (run as a user agent that
//                                               claims the helper's service name in the user's session)
//   legacy-status --plist PATH                  SMAppService.statusForLegacyPlist(at:)
//   agent-register | agent-unregister | agent-status --plist-name NAME
//                                               SMAppService.agent(plistName:) of the enclosing app (H2)
//
// With --out FILE the JSON object goes to FILE instead of stdout (for a start through `open`).
//
// The experiment compiles this file three times with different marks, so that each build has its own
// cdhash: the genuine client, a second (newer) build, and an impostor.

#if ZC_IMPOSTOR
let buildMark = "zcspike-h1-client-impostor-build"
#elseif ZC_BUILD_B
let buildMark = "zcspike-h1-client-second-build"
#else
let buildMark = "zcspike-h1-client-first-build"
#endif

let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func emit(_ object: [String: Any]) {
    var record = object
    record["mark"] = buildMark
    record["pid"] = Int(getpid())
    record["uid"] = Int(getuid())
    record["euid"] = Int(geteuid())
    // ZC_INJECTED is set by the test library's constructor when dyld loaded it into this process.
    record["injected"] = getenv("ZC_INJECTED") != nil
    record["dyldInsertVisible"] = getenv("DYLD_INSERT_LIBRARIES") != nil
    guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
    // Started through LaunchServices (`open`) a program has no stdout to speak of: --out names a file.
    if let path = option("--out") {
        try? (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
    } else {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}

func describe(_ error: Error) -> [String: Any] {
    let value = error as NSError
    return ["domain": value.domain, "code": value.code, "description": value.localizedDescription]
}

/// What came back from the helper, collected from whichever queue NSXPC calls on.
final class Outcome {
    private let lock = NSLock()
    private let arrived = DispatchSemaphore(value: 0)
    private var reply: String?
    private var failure: [String: Any]?
    private var events: [String] = []

    func answered(_ text: String) {
        lock.lock()
        reply = text
        events.append("reply")
        lock.unlock()
        arrived.signal()
    }

    func failed(_ error: Error) {
        lock.lock()
        failure = describe(error)
        events.append("error")
        lock.unlock()
        arrived.signal()
    }

    func note(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
        arrived.signal()
    }

    func wait(seconds: Double) -> Bool {
        return arrived.wait(timeout: .now() + seconds) == .success
    }

    func snapshot() -> (reply: String?, failure: [String: Any]?, events: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (reply, failure, events)
    }
}

/// Privileged (the default): only a job in the system domain, which only root can put there, can hold
/// the name. Without it the lookup starts in the caller's own session, where any process of the user
/// can register the same name (H1-9).
func connect(_ service: String, privileged: Bool) -> NSXPCConnection {
    let connection = NSXPCConnection(machServiceName: service, options: privileged ? .privileged : [])
    connection.remoteObjectInterface = NSXPCInterface(with: ZCH1Protocol.self)
    return connection
}

func call() -> Never {
    guard let service = option("--service"), let tag = option("--tag") else {
        emit(["command": "call", "ok": false, "failure": "usage: call --service NAME --tag TAG"])
        exit(2)
    }
    let timeout = Double(option("--timeout") ?? "") ?? 6
    let serverRequirement = option("--require-server")
    let privileged = !arguments.contains("--no-privileged")
    let started = Date()
    let connection = connect(service, privileged: privileged)
    if let requirement = serverRequirement {
        connection.setCodeSigningRequirement(requirement)
    }
    let outcome = Outcome()
    connection.invalidationHandler = { outcome.note("invalidated") }
    connection.interruptionHandler = { outcome.note("interrupted") }
    connection.resume()
    let proxy = connection.remoteObjectProxyWithErrorHandler { error in outcome.failed(error) }
    guard let remote = proxy as? ZCH1Protocol else {
        emit(["command": "call", "service": service, "tag": tag, "ok": false,
              "failure": "the proxy is not a ZCH1Protocol"])
        exit(2)
    }
    remote.hello(tag) { text in outcome.answered(text) }
    let inTime = outcome.wait(seconds: timeout)
    // A little longer, so that an error or an invalidation following the first event is recorded too.
    usleep(200_000)
    let serverPid = connection.processIdentifier
    let serverEuid = connection.effectiveUserIdentifier
    connection.invalidate()
    let seen = outcome.snapshot()
    var record: [String: Any] = [
        "command": "call", "service": service, "tag": tag, "privileged": privileged,
        "ok": seen.reply != nil, "inTime": inTime, "events": seen.events,
        "elapsedMs": Int(Date().timeIntervalSince(started) * 1000),
        "serverPid": Int(serverPid), "serverEuid": Int(serverEuid),
        "serverRequirement": serverRequirement ?? "none",
    ]
    if let reply = seen.reply {
        record["reply"] = reply
    }
    if let failure = seen.failure {
        record["error"] = failure
    }
    emit(record)
    exit(seen.reply != nil ? 0 : 1)
}

func race() -> Never {
    guard let service = option("--service"), let tag = option("--tag"), let target = option("--exec") else {
        emit(["command": "race", "failure": "usage: race --service NAME --tag TAG --exec PATH"])
        exit(2)
    }
    let connection = connect(service, privileged: true)
    connection.resume()
    let proxy = connection.remoteObjectProxyWithErrorHandler { _ in }
    guard let remote = proxy as? ZCH1Protocol else {
        emit(["command": "race", "tag": tag, "failure": "the proxy is not a ZCH1Protocol"])
        exit(2)
    }
    remote.hello(tag) { _ in }
    connection.scheduleSendBarrierBlock {
        // The call has left this process. Now become the genuine client: same pid, other code.
        let sentAt = String(format: "%.3f", Date().timeIntervalSince1970)
        let argv = [target, "linger", "--seconds", "1", "--tag", tag, "--sent-at", sentAt]
        var pointers: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
        pointers.append(nil)
        execv(target, pointers)
        emit(["command": "race", "tag": tag, "failure": "exec failed: " + String(cString: strerror(errno))])
        exit(3)
    }
    sleep(5)
    emit(["command": "race", "tag": tag, "failure": "the send barrier did not run within 5 s"])
    exit(4)
}

func linger() -> Never {
    // When this image started: a helper event later than this happened after the exec.
    let startedAt = Date().timeIntervalSince1970
    let seconds = min(max(Double(option("--seconds") ?? "") ?? 1, 0), 30)
    usleep(useconds_t(seconds * 1_000_000))
    emit(["command": "linger", "tag": option("--tag") ?? "", "startedAt": startedAt,
          "sentAt": Double(option("--sent-at") ?? "") ?? 0,
          "sleptMs": Int((Date().timeIntervalSince1970 - startedAt) * 1000)])
    exit(0)
}

/// The decoy's answer: anybody gets one, and it says that it is the decoy.
final class DecoyAnswer: NSObject, ZCH1Protocol {
    private let service: String

    init(service: String) {
        self.service = service
        super.init()
    }

    func hello(_ tag: String, withReply reply: @escaping (String) -> Void) {
        reply("decoy service=\(service) pid=\(getpid()) euid=\(geteuid()) tag=\(tag)")
    }
}

final class DecoyGate: NSObject, NSXPCListenerDelegate {
    private let service: String

    init(service: String) {
        self.service = service
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ZCH1Protocol.self)
        connection.exportedObject = DecoyAnswer(service: service)
        connection.resume()
        return true
    }
}

var decoyObjects: [AnyObject] = []

func decoy() -> Never {
    guard let service = option("--service") else {
        emit(["command": "decoy", "failure": "usage: decoy --service NAME [--seconds N]"])
        exit(2)
    }
    // It never outlives the experiment by much, whatever happens to the job.
    let seconds = min(max(Double(option("--seconds") ?? "") ?? 60, 1), 300)
    let gate = DecoyGate(service: service)
    let listener = NSXPCListener(machServiceName: service)
    listener.delegate = gate
    listener.resume()
    decoyObjects = [gate, listener]
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
    dispatchMain()
}

func statusName(_ status: SMAppService.Status) -> String {
    switch status {
    case .notRegistered: return "notRegistered"
    case .enabled: return "enabled"
    case .requiresApproval: return "requiresApproval"
    case .notFound: return "notFound"
    @unknown default: return "unknown"
    }
}

func legacyStatus() -> Never {
    guard let plist = option("--plist") else {
        emit(["command": "legacy-status", "failure": "usage: legacy-status --plist PATH"])
        exit(2)
    }
    let status = SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: plist))
    emit(["command": "legacy-status", "plist": plist, "status": statusName(status)])
    exit(0)
}

func agent(_ action: String) -> Never {
    guard let name = option("--plist-name") else {
        emit(["command": action, "failure": "usage: \(action) --plist-name NAME"])
        exit(2)
    }
    let service = SMAppService.agent(plistName: name)
    var record: [String: Any] = ["command": action, "plistName": name, "bundle": Bundle.main.bundlePath,
                                 "statusBefore": statusName(service.status)]
    do {
        switch action {
        case "agent-register": try service.register()
        case "agent-unregister": try service.unregister()
        default: break
        }
        record["ok"] = true
    } catch {
        record["ok"] = false
        record["error"] = describe(error)
    }
    record["statusAfter"] = statusName(service.status)
    emit(record)
    exit((record["ok"] as? Bool) == true ? 0 : 1)
}

switch arguments.first ?? "" {
case "call": call()
case "race": race()
case "linger": linger()
case "decoy": decoy()
case "legacy-status": legacyStatus()
case "agent-register", "agent-unregister", "agent-status": agent(arguments[0])
default:
    emit(["command": arguments.first ?? "", "failure": "unknown command"])
    exit(2)
}
