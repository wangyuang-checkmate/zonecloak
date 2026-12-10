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

// MARK: - The monotonic clock of the deadlines

// An extension of the helper's own `MonotonicClock` (Helper.swift), not a second type of that name
// in this module (0.4.6, after the third review: two would not compile).
extension MonotonicClock {
    /// Seconds of `DispatchTime.uptimeNanoseconds`, the clock of the stop's and the write lock's
    /// deadlines (`ToolLimit`): never set back.
    static func seconds() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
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

/// Earlier applies' references a newer one replaced on record, until each is given back (0.4.6,
/// after the third review; round 4: a set, not one slot, since two replacements may come without
/// a release between them and the first would be lost). Each leaves on a successful release or
/// once a reading of pf no longer lists it (`TunnelGuard.tokensToRelease`). In memory only.
final class EarlierTunnelTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Set<String> = []

    var current: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return tokens
    }

    func insert(_ value: String) {
        lock.lock()
        tokens.insert(value)
        lock.unlock()
    }

    func remove(_ value: String) {
        lock.lock()
        tokens.remove(value)
        lock.unlock()
    }
}

/// pf's references a restore gave back whose entry the record still holds (0.4.6, after the third
/// review of the macOS layer): a look's restore releases under the write lock, then reads pf again
/// before its last step drops the token from the record. A stop in between must not release that
/// value again (`TunnelGuard.tokensToRelease`): pf may have handed it to another tool meanwhile.
/// Added under the write lock once `pfctl -X` succeeded; dropped once the record no longer holds
/// the token. In memory only.
final class ReleasedTunnelTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Set<String> = []

    var current: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return tokens
    }

    func insert(_ value: String) {
        lock.lock()
        tokens.insert(value)
        lock.unlock()
    }

    /// Forgets `value`: `pfctl -E` handed it to the helper again, and it is the helper's own.
    func remove(_ value: String) {
        lock.lock()
        tokens.remove(value)
        lock.unlock()
    }

    /// Keeps only those the record still holds (`nil`: none).
    func keep(only recorded: String?) {
        lock.lock()
        tokens = tokens.filter { $0 == recorded }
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
    /// ruleset evaluates `com.apple/*` (the router block's readers, for the guard's anchor). Each
    /// tool runs within `limit`; one out of time is not run, and what it reads is not known.
    static func pf(limit: ToolLimit = .fixed(10)) -> TunnelGuardReading {
        func run(_ arguments: [String]) -> Runner.Result? {
            guard let t = limit.next() else { return nil }
            return Runner.run(pfctl, arguments, timeout: t)
        }
        let info = run(["-s", "info"])
        let enabled = info.flatMap { $0.succeeded ? RouterBlock.enabled(info: $0.output) : nil }
        var loaded: TunnelGuardLoaded?
        if let anchor = run(["-a", TunnelGuard.anchor, "-s", "rules"]) {
            if anchor.succeeded {
                loaded = TunnelGuard.loaded(rules: anchor.output)
            } else if anchor.errors.contains("does not exist") || anchor.output.contains("does not exist") {
                loaded = TunnelGuardLoaded(interfaces: [], nodes: [])
            }
        }
        let references = run(["-s", "References"])
        let tokens = references.flatMap { $0.succeeded ? RouterBlock.tokens(references: $0.output) : nil }
        let main = run(["-s", "rules"])
        let reaches = main.flatMap { $0.succeeded ? $0.output.contains("anchor \"com.apple/*\"") : nil }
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
    static func load(_ rules: String, timeout: Double = 10) -> Bool {
        Runner.run(pfctl, ["-a", TunnelGuard.anchor, "-f", "-"], timeout: timeout, input: Data(rules.utf8)).succeeded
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
        // Before anything else (0.4.6, after the third review): not wanted forgets what failed
        // before, also with nothing on record, where the look ends right here.
        TunnelGuard.noteLook(&tunnelGuardMemory, wanted: fixState.isWanted(.tunnelOutsideBlocked))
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
    /// confirmed in time clears the failures; one it did not counts only as `.restore(.notConfirmed)`
    /// (`TunnelGuard.noteDecided`). An agent that cannot read the apply (`FixVersions.agentReads`
    /// for the version of its last heartbeat; none yet since the start is one that cannot) could
    /// never confirm one: the guard waits for it.
    func decideTunnelGuard(_ facts: TunnelGuardFacts, stopping: Bool) -> TunnelGuardDecision {
        dispatchPrecondition(condition: .onQueue(core))
        let wanted = fixState.isWanted(.tunnelOutsideBlocked)
        TunnelGuard.noteLook(&tunnelGuardMemory, wanted: wanted)
        var confirmation = TunnelGuard.confirmation(tunnelGuardMemory, exitConfirmedAt: tunnelExitConfirmedAt, now: now)
        if confirmation == .confirmed {
            TunnelGuard.noteConfirmed(&tunnelGuardMemory)
            confirmation = .notWaiting
        }
        let input = TunnelGuardInput(now: now, wanted: wanted, protectionEnabled: record.enabled, tunnelCarriesDefault: facts.tunnel,
                                     interfaces: facts.interfaces, nodes: facts.nodes, dnsSafe: facts.dnsSafe, reading: facts.reading,
                                     entry: record.originals.tunnelGuard, laterVersion: record.originals.unknownItems["tunnelGuard"] != nil,
                                     holding: TunnelGuard.holding(tunnelGuardMemory, now: now), probation: updateProbation,
                                     stopping: stopping, confirmation: confirmation,
                                     agentReadsApply: FixVersions.agentReads(.tunnelGuardApplied, agentVersion: report?.version))
        let decision = TunnelGuard.decide(input)
        TunnelGuard.noteDecided(decision, &tunnelGuardMemory, now: now)
        return decision
    }

    /// Record (the entry saved before anything is written), take pf's reference when needed (its
    /// token into the entry), load the rules, then kill the states opened before the block. Off
    /// the core queue. pf is written under `tunnelWriteLock` and only while the stop has not closed
    /// the gate; the lock is never held across a `core.sync` (the stop runs on the core queue and
    /// waits for the lock only so long), so a reference pf hands out waits in `pendingTunnelToken`
    /// until the record holds it. The tools under the lock run against one deadline
    /// (`TunnelGuard.lockedLimit`), shorter than the stop's wait for the lock with a killed tool's
    /// end included: no pfctl started here can commit after the stop has flushed.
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
            let limit = TunnelGuard.lockedLimit(clock: MonotonicClock.seconds)
            if enable {
                guard let t = limit.next() else { return ("tunnel-guard: out of time under the write lock: nothing written", false) }
                guard let returned = PFControl.enable(timeout: t) else { return ("tunnel-guard: pf could not be enabled", false) }
                // A value given back before and handed out again is this apply's own now.
                releasedTunnelTokens.remove(returned)
                earlierTunnelTokens.remove(returned)
                pendingTunnelToken.set(returned)
                token = returned
            }
            // The gate can have closed meanwhile only if the stop gave up waiting for this lock
            // (the deadline makes that one that never comes): nothing loaded then.
            guard !tunnelWriteGate.isClosed else { return ("tunnel-guard: the helper is stopping: nothing loaded", false) }
            // The load leaves the re-check's flush its time (`TunnelGuard.lockedLoadTime`, round 5).
            guard let t = TunnelGuard.lockedLoadTime(limit.next()) else {
                return ("tunnel-guard: out of time under the write lock: nothing loaded", false)
            }
            let loaded = TunnelGuardReader.load(rules, timeout: t)
            // The stop's early flush (`closeTunnelGuardAtStop`) runs without this lock and may
            // have come while the load ran (0.4.6, round 4): what it loaded goes again at once,
            // still under the lock, not only at the stop's locked restore, which comes after the
            // thaw and the other restores (launchd may kill the helper before). Round 5: also
            // after a load that failed (one killed at its limit may have committed), with a fixed
            // time of its own (`TunnelGuard.recheckFlush`), never what is left of the section.
            if tunnelWriteGate.isClosed {
                let flushed = TunnelGuardReader.flush(timeout: TunnelGuard.recheckFlush)
                return ("tunnel-guard: the helper is stopping: the rules " + (loaded ? "just loaded" : "(the load failed)") + " were flushed"
                        + (flushed ? "" : " (the flush failed)"), false)
            }
            guard loaded else { return ("tunnel-guard: the rules could not be loaded", false) }
            return nil
        }
        let failed = writePF()
        // The reference on record now, the lock let go (also when the load failed: the next
        // restore gives it back).
        if let token = token {
            // The earlier reference the new one replaces on record stays visible until it is given
            // back (`earlierTunnelTokens`, 0.4.6, after the third review): set in the same step as
            // the swap, on the core queue, where the stop runs, so that the stop always finds it in
            // one place or the other.
            let (earlier, recorded): (String?, Bool) = core.sync {
                let old = record.originals.tunnelGuard?.token
                if let old = old, old != token { earlierTunnelTokens.insert(old) }
                record.originals.tunnelGuard?.token = token
                return (old, record.originals.tunnelGuard?.token == token && saveRecord())
            }
            if recorded {
                pendingTunnelToken.clear(token)
            } else {
                log.write("tunnel-guard: the record could not be saved with pf's reference (kept in memory)")
            }
            // A reference of an earlier apply that pf still lists: released once the new one is on
            // record, under the write lock (never beside a restore's releases or the stop's), and
            // only while the stop has not closed the gate; otherwise the next restore or the stop
            // gives it back. One pf did not list is no longer ZoneCloak's.
            // Any earlier one that reading no longer listed is no longer ZoneCloak's either (round 4:
            // earlier ones not given back accumulate until a release or such a reading).
            if let listed = facts.reading.tokens {
                for one in earlierTunnelTokens.current where one != token && !listed.contains(one) {
                    earlierTunnelTokens.remove(one)
                }
            }
            if let old = earlier, old != token {
                if facts.reading.tokens?.contains(old) != true {
                    earlierTunnelTokens.remove(old)
                } else if recorded {
                    let locked = tunnelWriteLock.lock(before: Date().addingTimeInterval(30))
                    if locked {
                        if !tunnelWriteGate.isClosed, let t = TunnelGuard.lockedLimit(clock: MonotonicClock.seconds).next(),
                           PFControl.release(old, timeout: t) {
                            earlierTunnelTokens.remove(old)
                        }
                        tunnelWriteLock.unlock()
                    }
                }
            }
        }
        if let failed = failed { return failed }
        core.sync { TunnelGuard.noteApplied(&tunnelGuardMemory, now: now) }
        let killed = TunnelGuardReader.killStates(local: facts.local, nodes: Set(nodes))
        return ("tunnel-guard: applied interfaces=\(interfaces.count) nodes=\(nodes.count)" + (enable ? " enabled" : "") + " states=\(killed)", true)
    }

    /// Flush the anchor, give pf's references back only while pf still lists them (the one on
    /// record and one not on record yet, `pendingTunnelToken`), then keep only a pause that has
    /// not ended (`TunnelGuard.entryAfterRestore`), once the anchor reads empty and the token is
    /// gone; the token given back leaves the record at once in any case (`TunnelGuard.entryAfterRelease`,
    /// round 4). A later version's item has no entry of this version's: no token on record is
    /// released and the item stays. `inline`: on the core queue (the stop, which holds the write
    /// lock already), else off it.
    ///
    /// Off the core queue (0.4.6, after the second review of the macOS layer), the flush, the
    /// reading of pf's references and the releases run under `tunnelWriteLock`, against its
    /// deadline (`TunnelGuard.lockedLimit`), and not once the stop has closed the gate: the stop's
    /// own restore never runs beside them, so no reference is released twice (a value pf may hand
    /// out again would be another tool's). The lock is never held across a `core.sync`: the token on
    /// record is read before it is taken (only this queue's applies change it, and the stop, which
    /// ends the helper), the pending one inside it. `limit`: the time of each tool outside the
    /// lock (the stop's: what is left of its budget). At a stop (0.4.6, after the third review)
    /// the flush, the reading of the references and each release get fixed times of their own
    /// (`stopFlush`, `TunnelGuard.stopToolLimit`), never what is left of the budget: a reference
    /// not on record yet would be lost with them. A reference given back is noted
    /// (`releasedTunnelTokens`) until the record no longer holds it, and never released twice.
    func restoreTunnelGuard(_ reason: TunnelGuardRestoreReason, inline: Bool, limit: ToolLimit = .fixed(10)) -> String {
        func onCore<T>(_ body: () -> T) -> T { inline ? body() : core.sync(execute: body) }
        let token: String? = onCore { () -> String? in record.originals.tunnelGuard?.token }
        var locked = false
        if !inline {
            locked = tunnelWriteLock.lock(before: Date().addingTimeInterval(30))
            guard locked else { return "tunnel-guard: restore (\(reason.rawValue)): the write lock was not free: nothing done" }
            guard !tunnelWriteGate.isClosed else {
                tunnelWriteLock.unlock()
                return "tunnel-guard: restore (\(reason.rawValue)): the helper is stopping: left to the stop"
            }
        }
        let section = inline ? TunnelGuard.stopToolLimit() : TunnelGuard.lockedLimit(clock: MonotonicClock.seconds)
        let pending = pendingTunnelToken.current
        let earlier = earlierTunnelTokens.current
        let flushTime: Double? = inline ? Helper.stopFlush : section.next()
        let flushed = flushTime.map { TunnelGuardReader.flush(timeout: $0) } ?? false
        var released = true
        if token != nil || pending != nil || !earlier.isEmpty {
            var listed: Set<String>?
            if let t = section.next() {
                let references = Runner.run(TunnelGuardReader.pfctl, ["-s", "References"], timeout: t)
                listed = references.succeeded ? RouterBlock.tokens(references: references.output) : nil
            }
            if listed == nil { released = false }
            for one in TunnelGuard.tokensToRelease(recorded: token, pending: pending, earlier: earlier, listed: listed,
                                                   released: releasedTunnelTokens.current) {
                if let t = section.next(), PFControl.release(one, timeout: t) {
                    releasedTunnelTokens.insert(one)
                    if one == pending { pendingTunnelToken.clear(one) }
                    if earlier.contains(one) { earlierTunnelTokens.remove(one) }
                } else {
                    released = false
                }
            }
            // One pf no longer lists was given back already (or a restart took it).
            if let listed = listed {
                if let pending = pending, !listed.contains(pending) { pendingTunnelToken.clear(pending) }
                for one in earlier where !listed.contains(one) { earlierTunnelTokens.remove(one) }
            }
        }
        if locked { tunnelWriteLock.unlock() }
        // The reference given back leaves the record now (0.4.6, round 5), before the reading
        // after it, which may take the rest of the stop's time (launchd may kill the helper
        // during it): a token left on record would be released again at the next start. The
        // update after that reading follows below.
        onCore { () -> Void in
            let next = TunnelGuard.entryAfterRelease(record.originals.tunnelGuard, released: releasedTunnelTokens.current)
            if next != record.originals.tunnelGuard {
                record.originals.tunnelGuard = next
                saveRecord()
            }
        }
        // What pf holds now; not read (out of the stop's time) is not taken for empty. The token
        // this restore gave back is gone, whatever pf lists now (a value it lists again is another
        // tool's).
        let after = TunnelGuardReader.pf(limit: limit)
        let empty = after.loaded?.isEmpty == true
        let tokenGone = TunnelGuard.tokenGone(token, listedAfter: after.tokens, released: releasedTunnelTokens.current)
        onCore { () -> Void in
            // The reference given back (or no longer listed) leaves the record at once, whatever
            // the anchor reads (0.4.6, round 4: with the flush failed or the stop's time spent, a
            // token left on record was released again at the next start, by then perhaps another
            // tool's); the rules stay on record, so that the next start still flushes
            // (`TunnelGuard.entryAfterRelease`). With the anchor empty too, only a pause stays.
            var next = TunnelGuard.entryAfterRelease(record.originals.tunnelGuard, released: releasedTunnelTokens.current,
                                                     listedAfter: after.tokens)
            if empty && tokenGone { next = TunnelGuard.entryAfterRestore(next, now: now) }
            if next != record.originals.tunnelGuard {
                record.originals.tunnelGuard = next
                saveRecord()
            }
            // Given back and no longer on record: nothing left to keep apart.
            releasedTunnelTokens.keep(only: record.originals.tunnelGuard?.token)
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

    /// The first thing a stop does (0.4.6, after the third review of the macOS layer), before the
    /// thaw and the lease's and the DNS fix's restores, which may take most of launchd's time: the
    /// gate closed (no rule is loaded from here on) and the anchor flushed, without the write lock
    /// and without the record (a flush is idempotent), so that no rule outlives a helper launchd
    /// kills later in its stop. The locked restore follows (`flushTunnelGuardOnStop`): it flushes
    /// again (for a load under way now) and gives pf's references back.
    func closeTunnelGuardAtStop() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        tunnelWriteGate.close()
        watchdogTimer?.cancel()
        watchdogTimer = nil
        let flushed = TunnelGuardReader.flush(timeout: Helper.stopFlush)
        log.write("tunnel-guard: closed at the stop" + (flushed ? "" : " (the flush failed)"))
    }

    /// At every stop, on the core queue: no rule is loaded from here on, and the anchor is flushed
    /// with pf's reference given back (`TunnelGuard.decide` with `stopping`: rules must never
    /// outlive the helper's watch). Always flushed, whatever the record says: a helper that died
    /// may have left rules it never recorded, and flushing an empty anchor does nothing.
    ///
    /// The stop waits `TunnelGuard.stopLockWait` for the write lock: longer than pf's writes under
    /// it may take, a killed tool's end included (`TunnelGuard.lockedLimit`), so that no pfctl an
    /// apply or a look's restore started can commit after this flush, or release a reference this
    /// restore releases too. Without the lock (a tool stuck in the kernel past its kill), only the
    /// anchor is flushed: no reference is released beside a holder that may release it too, and
    /// those on record stay for the next start. The flush, the reading of the references and the
    /// releases get fixed times of their own; the reading after them what is left of the stop's
    /// budget (`limit`, `StopTakeBack.limit`).
    func flushTunnelGuardOnStop(limit: ToolLimit) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        tunnelWriteGate.close()
        watchdogTimer?.cancel()
        watchdogTimer = nil
        let locked = tunnelWriteLock.lock(before: Date().addingTimeInterval(TunnelGuard.stopLockWait))
        guard locked else {
            let flushed = TunnelGuardReader.flush(timeout: Helper.stopFlush)
            log.write("tunnel-guard: the write lock was not free at the stop: flushed only" + (flushed ? "" : " (the flush failed)")
                      + ", the references kept for the next start")
            return
        }
        defer { tunnelWriteLock.unlock() }
        let line = restoreTunnelGuard(.stopping, inline: true, limit: limit)
        log.write(line)
    }

    /// The time of the stop's flush of the anchor, whatever is left of its budget: the rules must
    /// never outlive the helper.
    static let stopFlush: Double = 3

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
