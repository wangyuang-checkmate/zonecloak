import Darwin
import Foundation
import ZCCore

/// `dev.lumen.helper admin <command>`: root-only maintenance for the installer, the uninstaller and
/// CI (`HelperAdminCommand`). Root could edit the root-only record by hand, so nothing here is a new
/// privilege; the point is that the record has one writer at a time:
/// - a running helper holds the record's lock: `admin` puts its request into the root-only folder
///   `HelperNames.adminDirectory` and waits for the helper's reply there (the helper looks every
///   second). The listener cannot be used: its code requirement admits the pinned agent only.
/// - with no helper running, `admin` takes the lock and carries the request out itself, with the
///   same code (`Helper` in offline mode: nothing is listened to or watched, nothing is frozen but
///   for the restore, no zone is written but the original put back).
/// The self-test only reads and runs in `admin` itself either way.
enum AdminCLI {
    static func run(_ arguments: [String]) -> Int32 {
        guard getuid() == 0 else {
            FileHandle.standardError.write(Data("admin: run it as root (sudo)\n".utf8))
            return 77
        }
        guard let command = HelperAdminCommand.parse(arguments) else {
            FileHandle.standardError.write(Data((HelperAdminCommand.usage + "\n").utf8))
            return 64
        }
        guard RootFiles.prepareDirectories() else {
            FileHandle.standardError.write(Data("admin: the helper's folder is not root's alone; nothing done\n".utf8))
            return 78
        }
        if case .selfTest(let json) = command {
            let pin = RootFiles.text(HelperNames.pinFile).flatMap { CodesignParse.isCDHash($0) ? $0 : nil }
            let result = SelfTest.run(pin: pin)
            print(json ? result.json() : "\(result)")
            return 0
        }
        if command == .thaw { return thaw() }
        if let descriptor = RootFiles.lockRecord(wait: 0) {
            defer { close(descriptor) }
            return offline(command)
        }
        return throughHelper(command)
    }

    /// `admin thaw` (0.4.0, `HelperUpdate.adminThaw`): the update job's last step. With a helper
    /// running (it holds the record's lock) nothing is done: whether the apps run is its decision.
    /// With none, every process on record as stopped goes on, each only while it still holds its
    /// recorded start time and runs as the owner on record (`ProcessTable.signal`); the record is
    /// read, never written, and no helper is started here. 0 when none of them is still stopped.
    private static func thaw() -> Int32 {
        let descriptor = RootFiles.lockRecord(wait: 0)
        defer { if let descriptor = descriptor { close(descriptor) } }
        switch HelperUpdate.adminThaw(helperRunning: descriptor == nil) {
        case .leaveToHelper:
            print("a helper is running: whether the apps run is its decision; nothing done")
            return 0
        case .thawAll:
            break
        }
        let log = HelperLog()
        guard let data = RootFiles.read(HelperNames.recordFile) else {
            print("no record: nothing on record as stopped")
            return 0
        }
        guard let record = try? HelperRecord.decode(data) else {
            log.write("admin thaw: the record cannot be read; nothing done")
            print("the record cannot be read: nothing done")
            return 1
        }
        let owner = record.ownerUID ?? 0
        var continued = Set<Int32>()
        var stillStopped = 0
        for target in record.frozen where !continued.contains(target.pid) {
            if ProcessTable.signal(SIGCONT, pid: target.pid, start: target.startTime, owner: owner) { continued.insert(target.pid) }
        }
        // A continued process runs again when its threads next run: a moment.
        if !continued.isEmpty { usleep(50_000) }
        for target in record.frozen {
            guard let state = ProcessTable.runState(target.pid), state.start == target.startTime else { continue }
            if state.status == ProcessTable.stopped { stillStopped += 1 }
        }
        log.write("admin thaw: continued \(continued.count) processes, \(stillStopped) still stopped")
        print("continued \(continued.count) processes" + (stillStopped > 0 ? ", \(stillStopped) still stopped" : ""))
        return stillStopped == 0 ? 0 : 1
    }

    /// No helper runs: the request is carried out here, under the record's lock.
    private static func offline(_ command: HelperAdminCommand) -> Int32 {
        let helper = Helper(mode: .offline)
        // A restore holds the protected apps frozen while it puts the Mac back. Ctrl-C, a closed
        // terminal or a stop in the middle of it must not leave them stopped, as the daemon's SIGTERM
        // does not: what was stopped goes on, and admin ends. Set up before anything can be stopped.
        var interruptions: [DispatchSourceSignal] = []
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: helper.core)
            source.setEventHandler {
                helper.thawAll(reason: "admin was interrupted")
                exit(130)
            }
            source.resume()
            interruptions.append(source)
        }
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        helper.core.async {
            helper.start()
            helper.execute(command) { ok, output in
                answer.set(ok, output)
                done.signal()
            }
        }
        done.wait()
        withExtendedLifetime(interruptions) {}
        print(answer.output)
        return answer.ok ? 0 : 1
    }

    /// A helper runs: the request goes into its folder, the reply comes back there.
    private static func throughHelper(_ command: HelperAdminCommand) -> Int32 {
        let id = UUID().uuidString
        let message = HelperAdminMessage(id: id, command: command)
        let request = HelperNames.adminDirectory + "/" + HelperAdminMessage.requestFile(id)
        let replyPath = HelperNames.adminDirectory + "/" + HelperAdminMessage.replyFile(id)
        guard let data = try? JSONEncoder().encode(message), RootFiles.write(data, to: request) else {
            FileHandle.standardError.write(Data("admin: the request could not be written\n".utf8))
            return 74
        }
        let limit: Double = command == .restoreAll ? 300 : 90
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if let reply = RootFiles.read(replyPath, maxBytes: 1 << 20) {
                unlink(replyPath)
                guard let decoded = try? JSONDecoder().decode(HelperAdminReply.self, from: reply), decoded.id == id else {
                    FileHandle.standardError.write(Data("admin: the reply could not be read\n".utf8))
                    return 74
                }
                print(decoded.output)
                return decoded.ok ? 0 : 1
            }
            usleep(100_000)
        }
        unlink(request)
        FileHandle.standardError.write(Data("admin: the helper did not answer\n".utf8))
        return 75
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var ok = false
        private(set) var output = ""

        func set(_ ok: Bool, _ output: String) {
            lock.lock()
            self.ok = ok
            self.output = output
            lock.unlock()
        }
    }
}

extension Helper {
    /// Every second: the requests `admin` left for the running helper.
    func serveAdminRequests() {
        guard mode == .daemon else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: HelperNames.adminDirectory)) ?? []
        for name in names.sorted() {
            guard let id = HelperAdminMessage.requestID(fileName: name) else { continue }
            let path = HelperNames.adminDirectory + "/" + name
            let data = RootFiles.read(path, maxBytes: 64 * 1024)
            unlink(path)
            guard let data = data, let message = try? JSONDecoder().decode(HelperAdminMessage.self, from: data), message.id == id else {
                writeAdminReply(HelperAdminReply(id: id, ok: false, output: "the request could not be read"))
                continue
            }
            log.write("admin: \(message.command)")
            execute(message.command) { ok, output in self.writeAdminReply(HelperAdminReply(id: id, ok: ok, output: output)) }
        }
    }

    private func writeAdminReply(_ reply: HelperAdminReply) {
        guard let data = try? JSONEncoder().encode(reply) else { return }
        RootFiles.write(data, to: HelperNames.adminDirectory + "/" + HelperAdminMessage.replyFile(reply.id))
    }

    /// One maintenance command, on the core queue, for the running helper or `admin` itself.
    func execute(_ command: HelperAdminCommand, completion: @escaping (Bool, String) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        switch command {
        case .status(let json):
            completion(true, statusOutput(json: json))
        case .selfTest(let json):
            runSelfTest {
                let result = self.selfTest
                completion(result != nil, json ? (result?.json() ?? "{}") : result.map { "\($0)" } ?? "no self-test")
            }
        case .setProtected(let paths):
            // The identifier each bundle states; the helper checks it again on the resolved bundle.
            var apps: [ProtectedApp] = []
            for path in paths {
                guard let identifier = RootFiles.bundleInfo(path).identifier else {
                    completion(false, "not an app bundle that can be read")
                    return
                }
                apps.append(ProtectedApp(bundleID: identifier, bundlePath: path))
            }
            perform(.setProtected(apps)) { ok in
                completion(ok, ok ? "\(apps.count) protected apps" : "refused: an app cannot be protected (see the helper's log)")
            }
        case .setEnabled(let on):
            perform(.setEnabled(on)) { ok in completion(ok, on ? "protection on" : "protection off") }
        case .restoreAll:
            restoreAll { ok, line in completion(ok, line) }
        case .setFixes(let fixes):
            // What the window's applyFixes asks for, as root (0.4.4: CI turns the opt-in system
            // DNS fix on and off with it): the same request, so the same run and the same look.
            perform(.applyFixes(fixes)) { ok in completion(ok, ok ? "\(fixes.count) fixes chosen" : "refused") }
        case .renewLease:
            // 0.4.5, for CI: the kept lease's renewal brought forward to now. Only a running
            // helper keeps a lease; `admin` alone does nothing.
            guard mode == .daemon else {
                completion(true, "no helper is running: nothing done")
                return
            }
            guard var entry = record.originals.leasePin, entry.phase == .pinned else {
                completion(false, "no lease is kept")
                return
            }
            entry.renewAt = now
            record.originals.leasePin = entry
            saveRecord()
            considerLeasePin("an administrator asked for a renewal")
            completion(true, "renewal started")
        case .pauseTunnelGuard(let minutes):
            // 0.4.6, for CI: the window's request, as root (`perform`, the same code the agent's
            // request reaches). Labels only: the helper's log has the reasons. With no helper
            // running, `admin` only records the pause (the offline mode looks at no guard), and
            // the line says so (`HelperAdminCommand.pauseReply`).
            guard let request = command.adminRequest else { completion(false, "refused"); return }
            let running = mode == .daemon
            perform(request) { ok in
                completion(ok, HelperAdminCommand.pauseReply(minutes: minutes, ok: ok, helperRunning: running))
            }
        case .resetBrowserCountry:
            guard let request = command.adminRequest else { completion(false, "refused"); return }
            perform(request) { ok in completion(ok, ok ? "browser country reset" : "refused (see the helper's log)") }
        case .thaw:
            // `AdminCLI.thaw` handles it without a helper; a running helper never lets the apps go
            // on behind its own lock (`HelperUpdate.adminThaw`).
            completion(true, "a helper is running: whether the apps run is its decision; nothing done")
        }
    }

    /// The status as the agent gets it (no original, no owner, no fingerprint), and whether a
    /// helper was running to give it. Whatever the agent's version: an administrator's status has
    /// the fixes of every version (0.4.5).
    func statusOutput(json: Bool) -> String {
        let current = status(forAgent: false)
        guard json else { return "\(current)" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let statusData = try? encoder.encode(current) else { return "{}" }
        return #"{"running":\#(mode == .daemon),"status":"# + String(decoding: statusData, as: UTF8.self) + "}"
    }
}
