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
    /// The services read again after a restore's writes (the look's own reading when none was made).
    var after: FixFacts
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
            let services = FixReading.networkServices(ipv6: false, dns: true)
            let look: DNSFollowLook? = core.sync { decideDNSFollow(services: services, stopping: false) }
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
    /// puts it back, and DNS pointing at a resolver that stopped cuts the Mac off. Blocking, with
    /// short limits: launchd waits for the end only so long. Writes under way on the fixes queue
    /// end first (`dnsWriteLock`); a look that has not reached its writes never does, as the helper
    /// ends before the core queue answers it.
    func restoreDNSFollowOnStop() {
        dispatchPrecondition(condition: .onQueue(core))
        guard mode == .daemon, !record.originals.dnsServers.isEmpty else { return }
        let services = FixReading.networkServices(ipv6: false, dns: true, timeout: 5)
        guard let look = decideDNSFollow(services: services, stopping: true) else { return }
        finishDNSFollow(carryOutDNSFollow(look, timeout: 5, waitForWrites: 10))
    }

    /// On the core queue: marks the settings the user changed while the fix stood (never written
    /// again), decides, and for an apply records each original first, saved before anything is
    /// written. `nil` when the services could not be listed: nothing is decided on no reading.
    func decideDNSFollow(services: [FixFacts.NetworkService]?, stopping: Bool) -> DNSFollowLook? {
        dispatchPrecondition(condition: .onQueue(core))
        guard let services = services else { return nil }
        let physical = services.filter(\.physical)
        let reconciled = DNSFollow.reconcile(originals: record.originals, services: physical)
        if reconciled.leftAlone > 0 {
            record.originals = reconciled.originals
            saveRecord()
            log.write("dns-follow: \(reconciled.leftAlone) setting(s) changed by someone else: left alone")
        }
        let input = DNSFollowInput(now: now, wanted: fixState.isWanted(.systemDNSFollowsVPN), protectionEnabled: record.enabled,
                                   probation: updateProbation, stopping: stopping,
                                   environment: recentEnvironment(mono: clock.now()) ?? .unknown, globalDNS: readDNSServers,
                                   listeners: resolverListeners, daemonVPN: daemonVPN,
                                   fakeIPWord: HelperLoop.probedFakeIP(report: report, dnsServers: readDNSServers), services: physical,
                                   originals: record.originals.dnsServers, laterServices: Set(record.originals.dnsUnreadable.keys),
                                   network: events?.signature)
        let (decision, memory) = DNSFollow.decide(input, memory: dnsFollowMemory)
        dnsFollowMemory = memory
        let current = FixFacts(networkServices: services, uplinkHasIPv4: false)
        var look = DNSFollowLook(decision: decision, input: input, current: current)
        switch decision {
        case .apply:
            // Record before write.
            let steps = DNSFollow.steps(decision, input: input)
            if HelperFixes.keepOriginals(of: steps, facts: current, in: &record.originals, at: now) { saveRecord() }
            look.planned = steps.count
            look.steps = HelperFixes.originalsKept(for: steps, in: record.originals)
        case .restore:
            let plan = DNSFollow.restorePlan(originals: record.originals, current: current)
            look.restore = plan
            look.steps = plan.steps
        case .wait:
            break
        }
        return look
    }

    /// Carries a look's steps out (`networksetup -setdnsservers`, a fixed argument list, no shell)
    /// while holding `dnsWriteLock`, and after a restore's writes reads the services again.
    /// Blocking: on the fixes queue, or on the core queue at the stop alone.
    func carryOutDNSFollow(_ look: DNSFollowLook, timeout: Double, waitForWrites: Double) -> DNSFollowDone {
        var done = DNSFollowDone(look: look, after: look.current)
        guard !look.steps.isEmpty else { return done }
        let locked = dnsWriteLock.lock(before: Date().addingTimeInterval(waitForWrites))
        for step in look.steps {
            guard let command = HelperFixes.command(for: step) else { continue }
            if FixReading.execute(command, log: log, timeout: timeout) { done.carried += 1 }
        }
        if locked { dnsWriteLock.unlock() }
        if look.restore != nil, let services = FixReading.networkServices(ipv6: false, dns: true, timeout: timeout) {
            done.after = FixFacts(networkServices: services, uplinkHasIPv4: false)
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
            if let plan = look.restore {
                // Forgotten: what reads as its original now, and what is the user's (changed since,
                // or left alone while the fix stood). A setting still holding the fix's value (a
                // write failed) or that cannot be read stays on record, to be tried at the next look.
                let remaining = HelperFixes.fixRecord(originals: record.originals, current: done.after)
                let settled = HelperFixes.settled(record: remaining, current: done.after, fixes: [.systemDNSFollowsVPN])
                let before = record.originals
                kept = DNSFollow.finishRestore(plan, settled: settled, originals: &record.originals)
                if record.originals != before { saveRecord() }
            }
            let notBack = record.originals.dnsServers.count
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
