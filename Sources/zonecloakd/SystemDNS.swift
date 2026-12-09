import Foundation
import ZCCore

/// One look of the system DNS fix (0.4.4, `DNSFollow`): what was decided on the core queue, and
/// what is to be written for it.
struct DNSFollowLook {
    var decision: DNSFollowDecision
    var input: DNSFollowInput
    /// The services as read for the look (`FixReading.networkServices`, with their DNS).
    var current: FixFacts
    /// An apply: the steps whose original is on record. A restore: the plan's steps.
    var steps: [FixStep] = []
    /// An apply: the steps `DNSFollow.steps` gave, before the originals were kept.
    var planned = 0
    /// A restore: the plan (`DNSFollow.restorePlan`).
    var restore: FixRestore?
}

/// What came of a look's writes.
struct DNSFollowDone {
    var look: DNSFollowLook
    /// Steps networksetup said it took.
    var carried = 0
    /// A restore: the services read again after its writes (made even when it had none), under
    /// `dnsWriteLock`. `nil` when no such reading could be made (a tool failed or the stop's time
    /// ran out, or the lock could not be had): nothing is forgotten on it, and every setting stays
    /// on record to be put back later. An apply: the look's own reading.
    var after: FixFacts?
}

/// Closed once, by the helper's stop (`restoreDNSFollowOnStop`), before it reads the services:
/// from then on no write of the fix's own (an apply) starts, so none can land after the stop put
/// the settings back and forgot them. Checked before each apply step, while holding
/// `dnsWriteLock`. Restore writes go on: they only put originals back.
final class DNSWriteGate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}

/// The system DNS following the VPN (0.4.4, U21 §2C): an opt-in fix of the helper's, decided by
/// `DNSFollow.decide` at every look. A look reads the network services and their DNS (networksetup,
/// as the IPv6 fix does, off the core queue), decides on the core queue with what the helper read
/// of the environment, the resolvers on port 53 and the agent's fake-IP word, records each
/// original before the first write (`HelperOriginals.dnsServers`, saved first), writes, and puts
/// the recorded settings back three-way when the tunnel or its resolver goes.
///
/// It looks after every reading of the environment (the ten second timer, a change of the network
/// or the routes, a wake), when the agent's fake-IP word on the DNS in effect changes, when an
/// administrator chooses the fixes, once the conditions have settled, once the word was due, and
/// at every stop of the helper (`Helper.stop`): the one setting a stop puts back.
///
/// The log has labels and counts only: never an address, a service's name or a network's.
extension Helper {
    /// Whether the services' DNS has to be read with the other facts of the fixes: the fix is
    /// wanted, or a setting of its is on record (to be put back).
    var dnsFollowConcerned: Bool {
        fixState.isWanted(.systemDNSFollowsVPN) || !record.originals.dnsServers.isEmpty
    }

    /// One look, on the fixes queue (after a run of the fixes already queued there: two writers of
    /// the same settings never run at once). One asked for while a look is under way follows it.
    /// `why` names the occasion for the reader of the code; the log says what was decided only.
    func considerDNSFollow(_ why: String) {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        guard dnsFollowConcerned else {
            // Not wanted and nothing on record: nothing to read, no process run, and no status
            // (an opt-in fix nobody asked for is left out of the report).
            if fixState.status[.systemDNSFollowsVPN] != nil {
                fixState.status[.systemDNSFollowsVPN] = nil
                saveFixes()
            }
            lastDNSFollowLine = nil
            return
        }
        guard !dnsFollowRunning else {
            dnsFollowAgain = true
            return
        }
        dnsFollowRunning = true
        fixesQueue.async { [self] in
            let reading = FixReading.dnsReading()
            let look: DNSFollowLook? = core.sync {
                decideDNSFollow(services: reading.services, location: reading.location, stopping: false)
            }
            let done = look.map { carryOutDNSFollow($0, timeout: 30, waitForWrites: 120) }
            core.async {
                self.dnsFollowRunning = false
                if let done = done { self.finishDNSFollow(done) }
                if self.dnsFollowAgain {
                    self.dnsFollowAgain = false
                    self.considerDNSFollow("again")
                }
            }
        }
    }

    /// At the stop (`Helper.stop`), on the core queue: every recorded setting goes back, whatever
    /// the mode, an update's swap included. The helper that starts next may be one from before the
    /// fix (an update rolled back): it keeps the record (`HelperOriginals.unknownItems`) and never
    /// puts it back, and DNS pointing at a resolver that stopped cuts the Mac off. Settings left to
    /// the user (`leftAlone`) have nothing to put back and stay the user's on record.
    ///
    /// In this order (review: the stop read the services while a look's write was under way, forgot
    /// the entry on that reading, and the write landed after it):
    /// 1. the gate closes (`dnsWriteGate`): no apply write of a look starts from here on;
    /// 2. `dnsWriteLock` is taken, waiting at most `DNSFollow.stopLockWait` for a write under way;
    /// 3. under it the services are read, the restore decided, written and read again, and the
    ///    record updated on that last reading alone.
    /// Without the lock (a write did not end in time) the restore is still written, but nothing is
    /// forgotten: a write may land after the reading, and the record must outlive it.
    /// Blocking, all of it within `DNSFollow.stopBudget` seconds: launchd waits for the end only
    /// so long. What the time does not allow stays on record for the next start.
    func restoreDNSFollowOnStop() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon else { return }
        dnsWriteGate.close()
        guard !record.originals.dnsServers.isEmpty else { return }
        let deadline = Date().addingTimeInterval(DNSFollow.stopBudget)
        let locked = dnsWriteLock.lock(before: Date().addingTimeInterval(DNSFollow.stopLockWait))
        defer { if locked { dnsWriteLock.unlock() } }
        let reading = FixReading.dnsReading(timeout: 5, deadline: deadline)
        guard let look = decideDNSFollow(services: reading.services, location: reading.location, stopping: true) else {
            log.write("dns-follow: the services could not be read at the stop: the settings stay on record")
            return
        }
        var done = writeDNSFollow(look, timeout: 5, deadline: deadline)
        if !locked {
            done.after = nil
            log.write("dns-follow: a write was still under way at the stop: the settings stay on record")
        }
        finishDNSFollow(done)
    }

    /// On the core queue: marks the settings the user changed while the fix stood (never written
    /// again), decides, and for an apply records each original first, saved before anything is
    /// written. `nil` when the services could not be listed: nothing is decided on no reading.
    /// `location` is the network location the services were read in (`FixReading.dnsReading`,
    /// `nil` when not known): only the settings on record of that location are read, written or
    /// forgotten (`DNSFollow.inLocation`), and nothing new is applied while one of another
    /// location is on record, or the location is not known.
    func decideDNSFollow(services: [FixFacts.NetworkService]?, location: String?, stopping: Bool) -> DNSFollowLook? {
        dispatchPrecondition(condition: .onQueue(core))
        guard let services = services else { return nil }
        let physical = services.filter(\.physical)
        // Also forgets the fix's earlier values once its last one reads as written, and an entry
        // whose service reads as its original with nothing of the fix's left, and makes a setting
        // left to the user the fix's again once it holds a value of the fix's: saved at once.
        let reconciled = DNSFollow.reconcile(originals: record.originals, services: physical, location: location)
        let ownAgain = record.originals.dnsServers.filter { service, entry in
            entry.leftAlone && reconciled.originals.dnsServers[service].map { !$0.leftAlone } == true
        }.count
        if reconciled.originals != record.originals {
            record.originals = reconciled.originals
            saveRecord()
        }
        if reconciled.leftAlone > 0 {
            log.write("dns-follow: \(reconciled.leftAlone) setting(s) changed by someone else: left alone")
        }
        if ownAgain > 0 {
            log.write("dns-follow: \(ownAgain) setting(s) left alone hold the fix's value again: the fix's to put back")
        }
        let input = DNSFollowInput(now: now, wanted: fixState.isWanted(.systemDNSFollowsVPN), protectionEnabled: record.enabled,
                                   probation: updateProbation, stopping: stopping,
                                   environment: recentEnvironment(mono: clock.now()) ?? .unknown, globalDNS: readDNSServers,
                                   listeners: resolverListeners, daemonVPN: daemonVPN,
                                   fakeIPWord: HelperLoop.probedFakeIP(report: report, dnsServers: readDNSServers), services: physical,
                                   originals: record.originals.dnsServers, laterServices: Set(record.originals.dnsUnreadable.keys),
                                   network: events?.signature, location: location)
        let (decision, memory) = DNSFollow.decide(input, memory: dnsFollowMemory)
        dnsFollowMemory = memory
        let current = FixFacts(networkServices: services, uplinkHasIPv4: false, networkLocation: location)
        var look = DNSFollowLook(decision: decision, input: input, current: current)
        switch decision {
        case .apply:
            // Record before write, on disk: saved at every apply, whether or not this one recorded
            // anything (an earlier save may have failed). Nothing is written whose original is not
            // on disk: after an unclean exit, the record is all that puts a setting back. The
            // steps not written count as failed writes: the status stays pending, then cannot.
            let steps = DNSFollow.steps(decision, input: input)
            HelperFixes.keepOriginals(of: steps, facts: current, in: &record.originals, at: now)
            let saved = steps.isEmpty || saveRecord()
            if !saved { log.write("dns-follow: the record could not be saved: nothing written") }
            look.planned = steps.count
            look.steps = DNSFollow.stepsToWrite(steps, originals: record.originals, recordSaved: saved, location: location)
        case .restore:
            let plan = DNSFollow.restorePlan(originals: record.originals, current: current)
            look.restore = plan
            look.steps = plan.steps
        case .wait:
            break
        }
        return look
    }

    /// Carries a look out while holding `dnsWriteLock` (`writeDNSFollow`): an apply's steps, or a
    /// restore's steps and the reading after them, made under the lock even when the restore has
    /// no step, so that what is forgotten goes by a reading no write of the fix's can follow.
    /// Blocking: on the fixes queue.
    func carryOutDNSFollow(_ look: DNSFollowLook, timeout: Double, waitForWrites: Double) -> DNSFollowDone {
        guard !look.steps.isEmpty || look.restore != nil else { return DNSFollowDone(look: look, after: look.current) }
        let locked = dnsWriteLock.lock(before: Date().addingTimeInterval(waitForWrites))
        defer { if locked { dnsWriteLock.unlock() } }
        var done = writeDNSFollow(look, timeout: timeout)
        // No lock: the stop holds it, or a write never ended. No reading is sure then.
        if !locked, look.restore != nil { done.after = nil }
        return done
    }

    /// The writes of a look (`networksetup -setdnsservers`, a fixed argument list, no shell), each
    /// within `timeout` and what is left before `deadline`, and for a restore the services read
    /// again after them. The caller holds `dnsWriteLock`, or gave up waiting for it. An apply's
    /// step is not started once the gate is closed (`dnsWriteGate`: the helper is stopping and
    /// puts the settings back). Nor is any step once the network location is not the one the look
    /// read the services in: networksetup writes the current location's service of that name,
    /// which is then another service. Blocking.
    func writeDNSFollow(_ look: DNSFollowLook, timeout: Double, deadline: Date? = nil) -> DNSFollowDone {
        var done = DNSFollowDone(look: look, after: look.current)
        let applying: Bool
        if case .apply = look.decision { applying = true } else { applying = false }
        for step in look.steps {
            if applying && dnsWriteGate.isClosed { break }
            guard let limit = DNSFollow.timeLimit(timeout, deadline: deadline) else { break }
            guard FixReading.networkLocation() == look.current.networkLocation else {
                log.write("dns-follow: the network location changed: the rest of the look is not written")
                break
            }
            guard let command = HelperFixes.command(for: step) else { continue }
            if FixReading.execute(command, log: log, timeout: limit) { done.carried += 1 }
        }
        if look.restore != nil {
            let reading = FixReading.dnsReading(timeout: timeout, deadline: deadline)
            done.after = reading.services.map { FixFacts(networkServices: $0, uplinkHasIPv4: false, networkLocation: reading.location) }
        }
        return done
    }

    /// On the core queue: what the writes came to goes into the record and the memory, where the
    /// fix stands into its status, and one line into the log when the decision changed.
    func finishDNSFollow(_ done: DNSFollowDone) {
        dispatchPrecondition(condition: .onQueue(core))
        let look = done.look
        var line: String
        switch look.decision {
        case .apply(_, let source):
            let failed = look.planned - done.carried
            dnsFollowMemory.noteWrites(failed: failed > 0, input: look.input)
            line = "dns-follow: applied source=\(source.rawValue) services=\(done.carried)" + (failed > 0 ? " failed=\(failed)" : "")
        case .restore(let reason):
            var kept = 0
            if let plan = look.restore, let after = done.after {
                // Forgotten: what reads as its original after the writes. What is the user's
                // (changed since, or left alone while the fix stood) is forgotten only when the fix
                // was turned off or protection was (`DNSFollowRestoreReason.forgetsUsersSettings`),
                // and kept as the user's otherwise. A setting still holding a value of the fix's (a
                // write failed) or that cannot be read stays on record, to be tried at the next look;
                // so does everything when there is no sure reading after the writes.
                let remaining = HelperFixes.fixRecord(originals: record.originals, current: after)
                let settled = HelperFixes.settled(record: remaining, current: after, fixes: [.systemDNSFollowsVPN])
                let before = record.originals
                kept = DNSFollow.finishRestore(plan, settled: settled, originals: &record.originals, reason: reason)
                if record.originals != before { saveRecord() }
            }
            let notBack = record.originals.dnsServers.values.filter { !$0.leftAlone }.count
            line = "dns-follow: restored reason=\(reason.rawValue) services=\(done.carried) kept=\(kept)"
                + (notBack > 0 ? " notBack=\(notBack)" : "")
        case .wait(let reason):
            line = "dns-follow: waiting reason=\(reason.rawValue)"
        }
        let status = DNSFollow.status(look.decision, input: look.input, memory: dnsFollowMemory)
        if fixState.status[.systemDNSFollowsVPN] != status {
            fixState.status[.systemDNSFollowsVPN] = status
            saveFixes()
        }
        if case .wait(.inEffect) = look.decision { line = "dns-follow: in effect" }
        if line != lastDNSFollowLine || done.carried > 0 {
            log.write(line)
            lastDNSFollowLine = line
        }
        // The next look when one is due before the next reading of the environment: once the
        // conditions have settled, and once the word that the target answers was due.
        let delay: Double?
        switch look.decision {
        case .wait(.settling): delay = DNSFollow.settle + 0.5
        case .apply, .wait(.verifying): delay = DNSFollow.verifyGrace + 1
        default: delay = nil
        }
        dnsFollowDue?.cancel()
        dnsFollowDue = nil
        guard let after = delay, !look.input.stopping else { return }
        let item = DispatchWorkItem { [weak self] in self?.considerDNSFollow("a look that was due") }
        dnsFollowDue = item
        core.asyncAfter(deadline: .now() + after, execute: item)
    }
}
