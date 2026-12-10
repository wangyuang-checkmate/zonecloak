import Darwin
import Foundation
import SystemConfiguration
import ZCCore
import ZCMac

// "Block traffic outside the tunnel" (0.4.6, `FixID.tunnelOutsideBlocked`), as the helper carries
// it out. What is decided is ZCCore's (`TunnelGuard`); here: reading pf, the route table and the
// resolvers' routes as root, recording before writing, loading and flushing the anchor with fixed
// argument lists (never a shell), the confirmation window, the watchdog, the captive-login pause
// and the flush at every stop. The log has labels and counts only: never an address, an
// interface's name, a token or a node.
//
// [unverified] Everything in this file runs on macOS only and was written without a Mac at hand:
// the z3 scenarios of 0.4.6 are what check it.

// MARK: - The watchdog

/// The core queue's last tick, for the watchdog on its own queue. The clock is
/// `DispatchTime.uptimeNanoseconds` (mach_absolute_time): monotonic, never set back, and it does
/// not run while the Mac sleeps, so that a sleep is never taken for a core queue that stopped
/// ticking (on waking the core queue ticks again within a second, before the watchdog's limit).
final class TunnelWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTick = DispatchTime.now().uptimeNanoseconds
    private var armed = false

    private static func seconds(_ nanoseconds: UInt64) -> Timestamp { Timestamp(nanoseconds) / 1_000_000_000 }

    /// On the core queue at every tick: the time, and whether rules of the guard may stand.
    func tick(armed: Bool) {
        lock.lock()
        lastTick = DispatchTime.now().uptimeNanoseconds
        self.armed = armed
        lock.unlock()
    }

    /// Whether the anchor is to be flushed now (`TunnelGuard.watchdogShouldFlush`). Once per
    /// stall: it disarms, and the next tick of the core queue arms it again.
    func shouldFlush() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard armed else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard TunnelGuard.watchdogShouldFlush(lastTick: TunnelWatchdog.seconds(lastTick), now: TunnelWatchdog.seconds(now)) else { return false }
        armed = false
        return true
    }
}

// MARK: - pf's reference between pfctl and the record

/// The reference `pfctl -E` just returned, until the record holds it (0.4.6, after the review of
/// the macOS layer): the apply does not wait on the core queue while it holds the write lock, so
/// a stop may come between the two; whatever restores or stops gives this one back too, while pf
/// lists it (`TunnelGuard.tokensToRelease`). In memory only.
final class PendingTunnelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    var current: String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    func set(_ value: String) {
        lock.lock()
        token = value
        lock.unlock()
    }

    /// Forgets `value` if it is the one kept (a newer one stays).
    func clear(_ value: String) {
        lock.lock()
        if token == value { token = nil }
        lock.unlock()
    }
}

// MARK: - Reading (blocking)

/// One reading for a decision of the guard's.
struct TunnelGuardFacts {
    var reading: TunnelGuardReading
    /// The physical interfaces (`LANReading.physicalInterfaces`); `nil` when not listed.
    var interfaces: [String]?
    /// `TunnelGuard.nodes`; `nil` when the route table or the routers could not be read.
    var nodes: [IPAddress]?
    /// `TunnelGuard.dnsSafe` over the system's resolvers.
    var dnsSafe: Bool?
    /// The tunnel carries the default route; `nil` when not known.
    var tunnel: Bool?
    /// The physical interfaces' own addresses, for the states opened before the block.
    var local: Set<IPAddress>
}

enum TunnelGuardReader {
    static let pfctl = PFControl.pfctl

    /// pf as the guard sees it: enabled, the anchor's rules, the references, and whether the main
    /// ruleset evaluates `com.apple/*` (the router block's readers, for the guard's anchor).
    static func pf(timeout: Double = 10) -> TunnelGuardReading {
        let info = Runner.run(pfctl, ["-s", "info"], timeout: timeout)
        let enabled = info.succeeded ? RouterBlock.enabled(info: info.output) : nil
        let anchor = Runner.run(pfctl, ["-a", TunnelGuard.anchor, "-s", "rules"], timeout: timeout)
        var loaded: TunnelGuardLoaded?
        if anchor.succeeded {
            loaded = TunnelGuard.loaded(rules: anchor.output)
        } else if anchor.errors.contains("does not exist") || anchor.output.contains("does not exist") {
            loaded = TunnelGuardLoaded(interfaces: [], nodes: [])
        }
        let references = Runner.run(pfctl, ["-s", "References"], timeout: timeout)
        let tokens = references.succeeded ? RouterBlock.tokens(references: references.output) : nil
        let main = Runner.run(pfctl, ["-s", "rules"], timeout: timeout)
        let reaches = main.succeeded ? main.output.contains("anchor \"com.apple/*\"") : nil
        return TunnelGuardReading(pfEnabled: enabled, loaded: loaded, tokens: tokens, mainReachesAnchor: reaches)
    }

    /// Everything a decision goes by. `environment`: the helper's last reading of it, while recent
    /// (`nil`: not known, and neither is the tunnel).
    static func read(environment: HelperEnvironment?) -> TunnelGuardFacts {
        let interfaces = LANReading.physicalInterfaces()
        let physical = Set(interfaces ?? [])
        // The tunnel: the environment's word, and the route the kernel picks now (a route socket
        // lookup; nothing is sent). Not known without a recent reading of the environment.
        var tunnel: Bool?
        if let environment = environment {
            tunnel = DaemonVPNPolicy.tunnelCarriesRoute(environment.conditions) && EnvironmentProbe.internetGoesThroughTunnel(.ipv4)
        }
        let addresses = InterfaceAddresses.read()
        var local: Set<IPAddress> = []
        for entry in addresses where physical.contains(entry.name) {
            if let address = IPAddress(entry.address) { local.insert(address) }
        }
        let safe = interfaces == nil ? nil : dnsSafe(physical: physical, addresses: addresses)
        return TunnelGuardFacts(reading: pf(), interfaces: interfaces, nodes: nodes(), dnsSafe: safe, tunnel: tunnel, local: local)
    }

    /// The VPN nodes: host routes a client added through a physical interface's router
    /// (`TunnelGuard.nodes`). `nil` when the route table or the services' routers cannot be read.
    /// A NetworkExtension VPN adds none: the guard then waits (`.noNode`).
    static func nodes() -> [IPAddress]? {
        let table = Runner.run("/usr/sbin/netstat", ["-rn"], timeout: 10)
        guard table.succeeded, let store = LANReading.store(), let services = LANReading.orderedServices() else { return nil }
        var routers: [(device: String, router: String?)] = []
        for service in services where EnvironmentParse.path(ofInterface: service.device) == .physical {
            let ipv4 = LANReading.value(store, "State:/Network/Service/\(service.id)/IPv4")
            let ipv6 = LANReading.value(store, "State:/Network/Service/\(service.id)/IPv6")
            routers.append((service.device, ipv4?["Router"] as? String))
            routers.append((service.device, ipv6?["Router"] as? String))
        }
        return TunnelGuard.nodes(routes: TunnelGuard.routes(netstat: table.output), physical: HelperExec046.routers(routers))
    }

    /// Whether the block leaves name resolution alone: each of the system's resolvers is on this
    /// Mac or routed into a tunnel (`TunnelGuard.resolverPath`, one route socket lookup each).
    static func dnsSafe(physical: Set<String>, addresses: [InterfaceAddresses.Entry]) -> Bool? {
        var paths: [TunnelGuardResolverPath] = []
        for server in Helper.dnsServers() {
            guard let address = HelperExec046.resolverAddress(server), let target = RouteSocket.target(server) else {
                paths.append(.unknown)
                continue
            }
            let lookup = RouteSocket.lookup(target)
            let answer = RouteQuery.answer(writeError: lookup.writeError, reply: lookup.reply, target: target,
                                           interfaces: addresses.map { (name: $0.name, address: $0.address) },
                                           nameOfIndex: RouteSocket.name(ofIndex:))
            paths.append(TunnelGuard.resolverPath(address, route: answer, physical: physical))
        }
        return TunnelGuard.dnsSafe(paths)
    }

    /// Loads the guard's rules into its anchor (they replace what it held).
    static func load(_ rules: String) -> Bool {
        Runner.run(pfctl, ["-a", TunnelGuard.anchor, "-f", "-"], timeout: 10, input: Data(rules.utf8)).succeeded
    }

    static func flush(timeout: Double = 10) -> Bool {
        Runner.run(pfctl, ["-a", TunnelGuard.anchor, "-F", "all"], timeout: timeout).succeeded
    }

    /// The states opened before the block from the physical side to anything but a node, killed
    /// pair by pair (`TunnelGuard.killArguments`: from that address to that address only). At most
    /// `limit` of them; returns how many were killed.
    static func killStates(local: Set<IPAddress>, nodes: Set<IPAddress>, limit: Int = 512) -> Int {
        // [需核实: the form `pfctl -s states` prints on 15, 26 and 27 (`TunnelGuard.states`); a
        // form that does not read kills nothing, which leaves connections opened before the block
        // to time out by themselves]
        let listed = Runner.run(pfctl, ["-s", "states"], timeout: 10)
        guard listed.succeeded else { return 0 }
        var killed = 0
        for state in TunnelGuard.statesToKill(TunnelGuard.states(listed.output), local: local, nodes: nodes).prefix(limit) {
            if Runner.run(pfctl, TunnelGuard.killArguments(state), timeout: 5).succeeded { killed += 1 }
        }
        return killed
    }
}

// MARK: - The guard

/// What one pass did, for the core queue.
struct TunnelGuardDone {
    var decision: TunnelGuardDecision
    var line: String?
}

extension Helper {
    /// Whether the guard is to be looked at: wanted, something of it on record (to be taken back
    /// or a pause), or no look yet since the start (rules a helper that died left in the anchor).
    var tunnelGuardConcerned: Bool {
        fixState.isWanted(.tunnelOutsideBlocked) || record.originals.tunnelGuard != nil
            || record.originals.unknownItems["tunnelGuard"] != nil || !tunnelGuardLooked
    }

    /// Whether rules of the guard may stand now: the watchdog is armed only then.
    var tunnelGuardMayStand: Bool {
        record.originals.tunnelGuard?.holdsRules == true || record.originals.unknownItems["tunnelGuard"] != nil
    }

    /// A look, on the guard's queue: at every reading of the environment, at every change of the
    /// routes, when the agent confirms the exit, at an administrator's word and at a pause. One
    /// asked for while a look is under way follows it.
    func considerTunnelGuard(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        guard tunnelGuardConcerned else {
            if fixState.status[.tunnelOutsideBlocked] != nil {
                fixState.status[.tunnelOutsideBlocked] = nil
                saveFixes()
            }
            tunnelGuardWait = nil
            lastTunnelGuardLine = nil
            return
        }
        guard !tunnelGuardRunning else {
            tunnelGuardAgain = true
            return
        }
        tunnelGuardRunning = true
        tunnelGuardLooked = true
        let environment = recentEnvironment(mono: clock.now())
        tunnelGuardQueue.async { [self] in
            let done = tunnelGuardPass(environment: environment)
            core.async {
                self.tunnelGuardRunning = false
                self.finishTunnelGuard(done)
                if self.tunnelGuardAgain {
                    self.tunnelGuardAgain = false
                    self.considerTunnelGuard("again")
                }
            }
        }
    }

    /// One pass, off the core queue (the guard's queue, or the fixes queue for restore-all).
    func tunnelGuardPass(environment: HelperEnvironment?) -> TunnelGuardDone {
        let facts = TunnelGuardReader.read(environment: environment)
        let decision = core.sync { decideTunnelGuard(facts, stopping: false) }
        switch decision {
        case .apply(let interfaces, let nodes, let enable):
            let applied = applyTunnelGuard(interfaces: interfaces, nodes: nodes, enable: enable, facts: facts)
            // Just written as decided: in effect from now; the next look reads it again.
            return TunnelGuardDone(decision: applied.ok ? .inEffect : decision, line: applied.line)
        case .restore(let reason):
            let line = restoreTunnelGuard(reason, inline: false)
            return TunnelGuardDone(decision: decision, line: line)
        case .inEffect, .wait:
            return TunnelGuardDone(decision: decision, line: nil)
        }
    }

    /// On the core queue: the confirmation window, then `TunnelGuard.decide`. An apply the agent
    /// confirmed in time clears the failures; one it did not counts only as `.restore(.notConfirmed)`.
    func decideTunnelGuard(_ facts: TunnelGuardFacts, stopping: Bool) -> TunnelGuardDecision {
        dispatchPrecondition(condition: .onQueue(core))
        let wanted = fixState.isWanted(.tunnelOutsideBlocked)
        if !wanted { TunnelGuard.noteNotWanted(&tunnelGuardMemory) }
        var confirmation = TunnelGuard.confirmation(tunnelGuardMemory, exitConfirmedAt: tunnelExitConfirmedAt, now: now)
        if confirmation == .confirmed {
            TunnelGuard.noteConfirmed(&tunnelGuardMemory)
            confirmation = .notWaiting
        }
        let input = TunnelGuardInput(now: now, wanted: wanted, protectionEnabled: record.enabled, tunnelCarriesDefault: facts.tunnel,
                                     interfaces: facts.interfaces, nodes: facts.nodes, dnsSafe: facts.dnsSafe, reading: facts.reading,
                                     entry: record.originals.tunnelGuard, laterVersion: record.originals.unknownItems["tunnelGuard"] != nil,
                                     holding: TunnelGuard.holding(tunnelGuardMemory, now: now), probation: updateProbation,
                                     stopping: stopping, confirmation: confirmation)
        let decision = TunnelGuard.decide(input)
        if decision == .restore(.notConfirmed) { TunnelGuard.noteFailed(&tunnelGuardMemory, now: now) }
        return decision
    }

    /// Record (the entry saved before anything is written), take pf's reference when needed (its
    /// token into the entry), load the rules, then kill the states opened before the block. Off
    /// the core queue. pf is written under `tunnelWriteLock` and only while the stop has not closed
    /// the gate; the lock is never held across a `core.sync` (the stop runs on the core queue and
    /// waits for the lock only so long), so a reference pf hands out waits in `pendingTunnelToken`
    /// until the record holds it.
    private func applyTunnelGuard(interfaces: [String], nodes: [IPAddress], enable: Bool, facts: TunnelGuardFacts) -> (line: String, ok: Bool) {
        guard let rules = TunnelGuard.rules(interfaces: interfaces, nodes: nodes) else { return ("tunnel-guard: nothing to load", false) }
        guard !tunnelWriteGate.isClosed else { return ("tunnel-guard: the helper is stopping: nothing written", false) }
        // The decision was made a moment ago; a pause, "not wanted" or protection off may have
        // come since the facts were read: checked again where the entry is written.
        let saved: Bool? = core.sync {
            let entry = record.originals.tunnelGuard
            guard TunnelGuard.mayWriteApply(entry: entry, wanted: fixState.isWanted(.tunnelOutsideBlocked), protectionEnabled: record.enabled,
                                            laterVersion: record.originals.unknownItems["tunnelGuard"] != nil, now: now) else { return nil }
            record.originals.tunnelGuard = TunnelGuard.entryBeforeApply(entry, interfaces: interfaces, nodes: nodes, tokens: facts.reading.tokens, now: now)
            return saveRecord()
        }
        guard let kept = saved else { return ("tunnel-guard: no longer to stand (a pause, not wanted or protection off): nothing written", false) }
        guard kept else { return ("tunnel-guard: the record could not be saved: nothing written", false) }
        // pf's writes, under the lock, while the gate is open; `nil` when they all went through.
        var token: String?
        func writePF() -> (line: String, ok: Bool)? {
            let locked = tunnelWriteLock.lock(before: Date().addingTimeInterval(30))
            defer { if locked { tunnelWriteLock.unlock() } }
            guard locked, !tunnelWriteGate.isClosed else { return ("tunnel-guard: the helper is stopping: nothing written", false) }
            if enable {
                guard let returned = PFControl.enable() else { return ("tunnel-guard: pf could not be enabled", false) }
                pendingTunnelToken.set(returned)
                token = returned
            }
            // The gate can have closed meanwhile only if the stop gave up waiting for this lock:
            // nothing loaded then.
            guard !tunnelWriteGate.isClosed else { return ("tunnel-guard: the helper is stopping: nothing loaded", false) }
            guard TunnelGuardReader.load(rules) else { return ("tunnel-guard: the rules could not be loaded", false) }
            return nil
        }
        let failed = writePF()
        // The reference on record now, the lock let go (also when the load failed: the next
        // restore gives it back).
        if let token = token {
            let (earlier, recorded): (String?, Bool) = core.sync {
                let old = record.originals.tunnelGuard?.token
                record.originals.tunnelGuard?.token = token
                return (old, record.originals.tunnelGuard?.token == token && saveRecord())
            }
            if recorded {
                pendingTunnelToken.clear(token)
            } else {
                log.write("tunnel-guard: the record could not be saved with pf's reference (kept in memory)")
            }
            // A reference of an earlier apply that pf still lists: released once the new one is
            // on record.
            if recorded, let old = earlier, old != token, facts.reading.tokens?.contains(old) == true { _ = PFControl.release(old) }
        }
        if let failed = failed { return failed }
        core.sync { TunnelGuard.noteApplied(&tunnelGuardMemory, now: now) }
        let killed = TunnelGuardReader.killStates(local: facts.local, nodes: Set(nodes))
        return ("tunnel-guard: applied interfaces=\(interfaces.count) nodes=\(nodes.count)" + (enable ? " enabled" : "") + " states=\(killed)", true)
    }

    /// Flush the anchor, give pf's references back only while pf still lists them (the one on
    /// record and one not on record yet, `pendingTunnelToken`), then keep only a pause that has
    /// not ended (`TunnelGuard.entryAfterRestore`), once the anchor reads empty and the token is
    /// gone. A later version's item has no entry of this version's: no token on record is
    /// released and the item stays. `inline`: on the core queue (the stop), else off it.
    func restoreTunnelGuard(_ reason: TunnelGuardRestoreReason, inline: Bool, timeout: Double = 10) -> String {
        func onCore<T>(_ body: () -> T) -> T { inline ? body() : core.sync(execute: body) }
        let token: String? = onCore { () -> String? in record.originals.tunnelGuard?.token }
        let pending = pendingTunnelToken.current
        let flushed = TunnelGuardReader.flush(timeout: timeout)
        var released = true
        if token != nil || pending != nil {
            let references = Runner.run(TunnelGuardReader.pfctl, ["-s", "References"], timeout: timeout)
            let listed = references.succeeded ? RouterBlock.tokens(references: references.output) : nil
            for one in TunnelGuard.tokensToRelease(recorded: token, pending: pending, listed: listed) {
                if PFControl.release(one) {
                    if one == pending { pendingTunnelToken.clear(one) }
                } else {
                    released = false
                }
            }
            // A pending reference pf no longer lists was given back already (or a restart took it).
            if let pending = pending, let listed = listed, !listed.contains(pending) { pendingTunnelToken.clear(pending) }
        }
        let after = TunnelGuardReader.pf(timeout: timeout)
        let empty = after.loaded?.isEmpty == true
        let tokenGone = token.map { after.tokens?.contains($0) == false } ?? true
        onCore { () -> Void in
            if empty && tokenGone {
                let next = TunnelGuard.entryAfterRestore(record.originals.tunnelGuard, now: now)
                if next != record.originals.tunnelGuard {
                    record.originals.tunnelGuard = next
                    saveRecord()
                }
            }
        }
        return "tunnel-guard: restored (\(reason.rawValue))" + (flushed ? "" : " flushFailed") + (released ? "" : " releaseFailed")
            + (empty && tokenGone ? "" : " kept")
    }

    /// On the core queue: the status, what the guard waits for, one line when it changed.
    func finishTunnelGuard(_ done: TunnelGuardDone) {
        dispatchPrecondition(condition: .onQueue(core))
        // A pause that ended, with no rules on record: nothing left to keep.
        if let entry = record.originals.tunnelGuard, !entry.holdsRules, (entry.pausedUntil ?? 0) <= now {
            record.originals.tunnelGuard = nil
            saveRecord()
        }
        let wanted = fixState.isWanted(.tunnelOutsideBlocked)
        let status = TunnelGuard.status(done.decision, wanted: wanted, failures: tunnelGuardMemory.failures)
        if fixState.status[.tunnelOutsideBlocked] != status {
            fixState.status[.tunnelOutsideBlocked] = status
            saveFixes()
        }
        tunnelGuardWait = TunnelGuard.waitReason(done.decision)
        let line = done.line ?? "tunnel-guard: \(done.decision)"
        if line != lastTunnelGuardLine {
            log.write(line)
            lastTunnelGuardLine = line
        }
    }

    /// An exit the agent submitted (0.4.6, after the review of the macOS layer): it confirms the
    /// apply that waits only when the agent sent it with that apply in hand, measured afresh for it
    /// (`TunnelGuard.submissionConfirms`), and the verdict shows it through the tunnel. The
    /// heartbeat's persisted exit state never confirms: a "confirmed" from before the block would
    /// pass for one through it. A look follows at once.
    func noteSubmittedExit(_ verdict: HelperVerdict) {
        dispatchPrecondition(condition: .onQueue(core))
        guard TunnelGuard.submissionConfirms(tunnelGuardMemory, verdict: verdict) else { return }
        tunnelExitConfirmedAt = now
        considerTunnelGuard("the agent measured the exit through the guard")
    }

    // MARK: The captive-login pause

    /// `AdminRequest.pauseTunnelGuard`: the pause's end recorded (saved before the anchor is
    /// flushed for it), then a look, which takes the rules back. 0 ends a pause early. Refused
    /// while a later version's item is on record: its form is not this version's to change.
    func pauseTunnelGuard(minutes: Int, completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        guard record.originals.unknownItems["tunnelGuard"] == nil else {
            log.write("tunnel-guard: a later version's guard is on record: the pause was refused")
            completion(false)
            return
        }
        let until = TunnelGuard.pausedUntil(minutes: minutes, now: now)
        guard minutes == 0 || until != nil else {
            completion(false)
            return
        }
        let before = record.originals.tunnelGuard
        record.originals.tunnelGuard = TunnelGuard.entryPaused(before, until: until, now: now)
        guard saveRecord() else {
            record.originals.tunnelGuard = before
            completion(false)
            return
        }
        log.write(until == nil ? "tunnel-guard: the pause ended" : "tunnel-guard: paused for \(minutes) minute(s)")
        considerTunnelGuard("a pause")
        completion(true)
    }

    // MARK: The watchdog and the stop

    /// The watchdog: every ten seconds on its own queue; the anchor is flushed (never the token
    /// released: that needs the record) when the core queue has not ticked for
    /// `TunnelGuard.watchdogLimit`. The next look, once the core queue runs again, decides anew.
    func startTunnelWatchdog() {
        guard mode == .daemon, watchdogTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(1))
        let watchdog = tunnelWatchdog
        let log = self.log
        timer.setEventHandler {
            guard watchdog.shouldFlush() else { return }
            let flushed = TunnelGuardReader.flush(timeout: 5)
            log.write("tunnel-guard: the core queue stopped ticking: the anchor was flushed" + (flushed ? "" : " (failed)"))
        }
        timer.resume()
        watchdogTimer = timer
    }

    /// At every stop, on the core queue: no rule is loaded from here on, and the anchor is flushed
    /// with pf's reference given back (`TunnelGuard.decide` with `stopping`: rules must never
    /// outlive the helper's watch). Always flushed, whatever the record says: a helper that died
    /// may have left rules it never recorded, and flushing an empty anchor does nothing.
    func flushTunnelGuardOnStop() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        tunnelWriteGate.close()
        watchdogTimer?.cancel()
        watchdogTimer = nil
        let locked = tunnelWriteLock.lock(before: Date().addingTimeInterval(2))
        defer { if locked { tunnelWriteLock.unlock() } }
        let line = restoreTunnelGuard(.stopping, inline: true, timeout: 3)
        log.write(line)
    }

    /// For the restore of everything, off the core queue (the fixes queue), after no fix is wanted
    /// any more: the guard taken back. Returns whether something of it is left.
    func restoreTunnelGuardForRestoreAll() -> Bool {
        let environment = core.sync { recentEnvironment(mono: clock.now()) }
        // On the guard's queue, after a look under way there: never beside one that applies.
        let done = tunnelGuardQueue.sync { tunnelGuardPass(environment: environment) }
        core.sync { finishTunnelGuard(done) }
        // A pause is no change of the Mac's: only rules or a token left count.
        return core.sync { record.originals.tunnelGuard?.holdsRules == true }
    }
}
