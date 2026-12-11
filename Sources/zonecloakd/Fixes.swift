import Darwin
import Foundation
import SystemConfiguration
import ZCCore

/// The helper's fixes executor (spec v2 §1 and §3): read what the fixes are about, record each
/// original first (`HelperOriginals`, saved before anything changes), carry the steps out, read
/// again to verify, report. Taking fixes back is three-way (`FixPlan.restore` over the record the
/// originals give). A fix that did not take is tried again when an administrator asks for the fixes
/// again, and once at every start of the helper (`HelperFixes.tryable`): it may have failed only
/// because its setting could not be read then. The checks after each zone change and every minute
/// look only at fixes that took (a stored city the system wrote again is removed again) or wait for
/// their moment (IPv6).
///
/// Location Services are the one setting whose file does not say whether it holds: locationd reads
/// it only when it starts. What a run did about them (`LocationAttempt`) decides where the fix
/// stands and whether its original may be forgotten, never the file read again; a write locationd
/// was not seen to take up is finished by a restart alone, at the start, at an administrator's
/// word, and at the next restore (`HelperFixes.restartsLocationdAlone`, `restoreRestartsLocationd`).
/// A write over a file that was ahead of locationd (it held a write of the helper's that locationd
/// never read) is never undone: the value it replaces is not what locationd holds
/// (`LocationWrite.fileAhead`).
///
/// Runs on the fixes queue; the record and the fixes' state are touched on the core queue only
/// (`core.sync` from here; the core queue never waits for this one).
extension Helper {
    /// Which fixes one run looks at (`HelperFixScope`, decided in ZCCore).
    typealias FixScope = HelperFixScope

    /// Applies the wanted fixes of the helper's in `scope` and takes back those no longer wanted.
    func runFixes(reason: String, scope: FixScope, completion: (() -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(core))
        guard !fixesRunning, !updateProbation else {
            // One run at a time. An administrator's request, the check at the start and a change of
            // what IPv6 should be follow the run under way: each happens once (`fixesAtStart`,
            // `lastIPv6Decision`), and dropped, it would not come again (IPv6 left off on a network
            // without IPv4 cuts the Mac off). The check of the stored cities is made by the next one,
            // and Location Services are tried again when `LocationRetry` says so next.
            // A helper on probation (`HelperUpdate.onProbation`) makes no fix: the same runs wait
            // until the update is confirmed or over.
            switch scope {
            case .admin, .start, .ipv6:
                core.asyncAfter(deadline: .now() + 1) { self.runFixes(reason: reason, scope: scope, completion: completion) }
            case .cities, .location, .dnsFollow:
                completion?()
            }
            return
        }
        fixesRunning = true
        let wanted = Set(fixState.wanted).intersection(HelperFixes.helperFixes)
        // At the start a fix found impossible before is tried again: it may have been so only
        // because its setting could not be read then (field review HELPER-SIP-1).
        let tryable = HelperFixes.tryable(scope: scope, wanted: fixState.wanted, status: fixState.status)
        let environment = self.environment?.value
        let ipv6Applied = !record.originals.ipv6Modes.isEmpty
        let ipv6 = environment.map {
            FixPlan.ipv6Decision(hasGlobalIPv6: $0.globalIPv6OutsideTunnel, raPresent: $0.ipv6RouterAdvertisedOutsideTunnel,
                                 uplinkHasIPv4: $0.uplinkHasIPv4, applied: ipv6Applied)
        } ?? .leave
        let previous = fixState.status
        let agentLocation = report?.locationServicesEnabled
        let takesBackUnwanted = HelperFixes.takesBackUnwanted(scope)
        // The services' DNS only while the system DNS fix is wanted or has settings on record
        // (0.4.4): its steps are `DNSFollow`'s, but taking it back when it is no longer wanted is
        // this run's, as for every fix of the helper's.
        let dns = dnsFollowConcerned
        // 0.4.6: Wi-Fi, the SMB names, the browsers' policies and the router advertisements, only
        // while a fix is about them (`FixReadingExtras`).
        let extras = fixReadingExtras()
        log.write("fixes: \(reason)")
        fixesQueue.async { [self] in
            let uplink = environment?.uplinkHasIPv4 ?? false
            var apply = tryable
            let facts = FixReading.facts(uplinkHasIPv4: uplink, dns: dns, extras: extras)
            // 0.4.6: a router advertisement on a physical service counts as much as a global
            // address (`FixFacts.ipv6RouterAdvertisedOnPhysical`), read here as root.
            let ipv6Now = environment.map {
                FixPlan.ipv6Decision(hasGlobalIPv6: $0.globalIPv6OutsideTunnel,
                                     raPresent: $0.ipv6RouterAdvertisedOutsideTunnel || facts.ipv6RouterAdvertisedOnPhysical,
                                     uplinkHasIPv4: $0.uplinkHasIPv4, applied: ipv6Applied)
            } ?? ipv6
            if ipv6Now != .apply { apply.remove(.ipv6OffOnPhysical) }
            let steps = FixPlan.plan(current: facts, wanted: apply, exitCountry: nil)
            let blockers = FixPlan.blockers(current: facts, wanted: apply, exitCountry: nil)
            let owner: String? = extras.browserOwner
            // Record before write.
            let doable: [FixStep] = core.sync {
                self.undoGeneric = FixPlan.genericName(modelFamily: facts.modelFamily)
                self.writeUndoList()
                var recorded = false
                // A Mac updated from 0.4.5 with the generic name on record has no SMB originals:
                // a value that is not the generic name's is recorded; one of the generic name's,
                // or none, cannot be known and is not recorded (`HelperFixes.smbOriginal`): no
                // take-back ever removes a key that is there.
                if apply.contains(.genericComputerName) {
                    recorded = HelperFixes.keepSMBOriginalsAfterUpdate(facts, in: &record.originals, at: now) || recorded
                }
                recorded = HelperFixes.keepOriginals(of: steps, facts: facts, in: &record.originals, at: now) || recorded
                guard !recorded || saveRecord() else { return [] }
                return HelperFixes.originalsKept(for: steps, in: record.originals, facts: facts)
            }
            // An original for Location Services on record: "off" in the file is the helper's own
            // write, whatever became of the fix's status since.
            let locationOnRecord: Bool = core.sync { self.record.originals.locationServices != nil }
            var carried: [FixStep] = []
            var location = LocationAttempt.nothing
            // 0.4.6: a name and an SMB key both: the names first, then netbiosd's own follow (up
            // to `HelperFixes.netbiosdFollow`), then the SMB keys planned again from what it left.
            let waits = HelperFixes.waitsForNetbiosd(doable)
            for step in doable where !(waits && Helper.isSMBTarget(step.target)) {
                if carryOut(step, restoring: false, location: &location, owner: owner) { carried.append(step) }
            }
            if waits {
                let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
                _ = Helper.waitForNetbiosd(generic: generic, derived: true)
                let again = FixReading.facts(uplinkHasIPv4: uplink, dns: dns, extras: extras)
                let smbSteps = FixPlan.plan(current: again, wanted: apply.intersection([.genericComputerName]), exitCountry: nil)
                    .filter { Helper.isSMBTarget($0.target) }
                let smbDoable: [FixStep] = core.sync {
                    let recorded = HelperFixes.keepOriginals(of: smbSteps, facts: again, in: &record.originals, at: now)
                    guard !recorded || saveRecord() else { return [] }
                    return HelperFixes.originalsKept(for: smbSteps, in: record.originals, facts: again)
                }
                for step in smbDoable {
                    if carryOut(step, restoring: false, location: &location, owner: owner) { carried.append(step) }
                }
            }
            // Off in locationd's file already, and never seen to go off: an earlier write that
            // locationd did not take up (0.3.0's, or one whose restart did not work). No step is
            // planned for it, so only the restart is left to do (review BRANCH-HELPER-2).
            if HelperFixes.restartsLocationdAlone(scope: scope, tried: apply, steps: steps, status: previous[.locationServicesOff],
                                                  originalOnRecord: locationOnRecord, agentReading: agentLocation,
                                                  file: Helper.locationServicesFromFile()) {
                let outcome = FixReading.restartLocationd()
                log.write("Location Services read off in locationd's preferences and were not seen to go off; " + outcome.logText)
                location = .restartedAlone(outcome)
            }
            var after = carried.isEmpty ? facts : FixReading.facts(uplinkHasIPv4: uplink, dns: dns, extras: extras)
            let remaining = FixPlan.plan(current: after, wanted: apply, exitCountry: nil)

            // What is no longer wanted goes back (what is wanted changes only by an administrator's
            // word, so only then and at the start), and IPv6 at once on a network without IPv4.
            var back: Set<FixID> = takesBackUnwanted ? Set(HelperFixes.helperFixes).subtracting(wanted) : []
            if ipv6Now == .restore { back.insert(.ipv6OffOnPhysical) }
            // The live fixes of 0.4.6 are taken back by their own looks (Wi-Fi, the guard).
            back.subtract([.wifiOffWhileProtected, .tunnelOutsideBlocked])
            let restored = back.isEmpty ? [] : takeBack(back, current: &after, dns: dns, extras: extras)

            core.sync {
                // Where each fix stands now is ZCCore's to say (`HelperFixState.take`); for Location
                // Services by what the run did and the agent's latest reading, never by the file alone.
                let run = HelperFixRun(tried: tryable, planned: apply, statusBefore: previous, steps: steps, remaining: remaining,
                                       blockers: blockers, carriedOut: carried, location: location,
                                       ipv6OnRecord: !record.originals.ipv6Modes.isEmpty, agentReading: report?.locationServicesEnabled)
                for line in fixState.take(run, now: now) { log.write(line) }
                if !restored.isEmpty { log.write("took back \(restored.count) settings") }
                saveFixes()
            }
            core.async {
                self.fixesRunning = false
                self.reconcile(nil)
                completion?()
            }
        }
    }

    /// Takes back every fix of the helper's (`nil`) or those given, for `restoreAll`. Completes
    /// with what is not back: settings that still hold the helper's value (a step failed) or that
    /// cannot be read (a network service that is gone). Settings somebody changed since are theirs:
    /// left as they are, and their originals forgotten (review HR-1).
    func restoreFixes(_ fixes: Set<FixID>?, completion: @escaping ([FixTarget]) -> Void) {
        dispatchPrecondition(condition: .onQueue(core))
        let environment = self.environment?.value
        let dns = dnsFollowConcerned
        let extras = fixReadingExtras()
        fixesQueue.async { [self] in
            var current = FixReading.facts(uplinkHasIPv4: environment?.uplinkHasIPv4 ?? false, dns: dns, extras: extras)
            core.sync {
                self.undoGeneric = FixPlan.genericName(modelFamily: current.modelFamily)
                self.writeUndoList()
            }
            let chosen = fixes ?? Set(HelperFixes.helperFixes)
            _ = takeBack(chosen, current: &current, dns: dns, extras: extras)
            let left: [FixTarget] = core.sync {
                let remaining = HelperFixes.fixRecord(originals: record.originals, current: current)
                let owed = fixState.locationRestartOwed
                let plan = FixPlan.restore(record: remaining, current: current, fixes: chosen)
                let changedSince = plan.conflicts.map(\.target)
                if let line = HelperFixes.conflictsLine(plan.conflicts) {
                    log.write("restore all: forgotten as somebody's since: " + line)
                }
                if !changedSince.isEmpty {
                    let back = HelperFixes.settled(record: remaining, current: current, fixes: chosen, locationRestartOwed: owed)
                    HelperFixes.forget(back + changedSince, remaining: remaining, in: &record.originals)
                    saveRecord()
                }
                // The system DNS settings the user changed while the fix stood (0.4.4) are the
                // user's: nothing to put back, and nothing left on record of them. Not one that
                // holds a value of the fix's (a write back failed): its original stays on record.
                if chosen.contains(.systemDNSFollowsVPN) {
                    let users = DNSFollow.usersSettings(originals: record.originals, current: current)
                    for service in users { record.originals.forgetDNS(service: service) }
                    if !users.isEmpty {
                        saveRecord()
                        log.write("dns-follow: kept \(users.count) setting(s) changed by someone else")
                    }
                }
                // Location Services whose restart is still owed are not back, though their file
                // reads as it was before.
                return HelperFixes.notBack(record: remaining, current: current, fixes: chosen, locationRestartOwed: owed)
            }
            core.async { completion(left) }
        }
    }

    /// Three-way: each recorded setting that still holds the helper's value gets its original back;
    /// those back as they were are forgotten. Returns the targets put back. On the fixes queue.
    ///
    /// Location Services are back only once locationd has read the original: written back without
    /// a restart seen to work, they keep their original on record and a mark that the restart is
    /// owed (`HelperFixState.locationRestartOwed`), and the next pass restarts locationd alone.
    /// What the pass did about them is the state's to take in (`HelperFixState.tookBack`).
    private func takeBack(_ fixes: Set<FixID>, current: inout FixFacts, dns: Bool, extras: FixReadingExtras) -> [FixTarget] {
        var record = core.sync { HelperFixes.fixRecord(originals: self.record.originals, current: current) }
        let owed = core.sync { self.fixState.locationRestartOwed }
        var restore = FixPlan.restore(record: record, current: current, fixes: fixes)
        var done: [FixTarget] = []
        var location = LocationAttempt.nothing
        // 0.4.6: the names go back first; netbiosd sets the SMB names from the restored names by
        // itself, in more than one step: they are judged only once it is done
        // (`HelperFixes.netbiosdSettled`, round 7), on a reading after that, as the record has them
        // then. What netbiosd derived from the names as they read when the SMB originals were
        // recorded counts as the helper's own there (`HelperFixes.fixRecord`, round 7): the
        // recorded originals go back over it. Whenever a name goes back with an SMB entry on
        // record (`restoreWaitsForNetbiosd`), not only when the first reading planned an SMB step:
        // a key read as its original before is written over by netbiosd's follow.
        var steps = restore.steps
        let generic = FixPlan.genericName(modelFamily: current.modelFamily)
        if HelperFixes.restoreWaitsForNetbiosd(steps, record: record) {
            let names: Set<FixTarget> = [.computerName, .localHostName, .hostName]
            // The SMB keys as they read before the names go back: what netbiosd changes in its
            // follow is its doing, whatever the shape (`HelperFixes.netbiosdWrote`).
            let before = FixReading.smbNames()
            for step in steps where names.contains(step.target) {
                if carryOut(step, restoring: true, location: &location, owner: extras.browserOwner) { done.append(step.target) }
            }
            let followed = Helper.waitForNetbiosdToSettle(generic: generic)
            log.write("restore: netbiosd after the names: \(followed.wait.rawValue)")
            current = FixReading.facts(uplinkHasIPv4: current.uplinkHasIPv4, dns: dns, extras: extras)
            let wrote = HelperFixes.netbiosdWrote(before: before, after: current.smbNames)
            if !wrote.isEmpty { log.write("restore: netbiosd changed in its follow: " + wrote.map(\.label).sorted().joined(separator: ", ")) }
            record = core.sync { HelperFixes.fixRecord(originals: self.record.originals, current: current, netbiosdWrote: wrote) }
            restore = FixPlan.restore(record: record, current: current, fixes: fixes)
            // The rest as usual (the DNS settings under their lock below), the names done.
            steps = restore.steps.filter { !names.contains($0.target) }
        }
        for step in steps {
            // A DNS setting of the system DNS fix is written under `dnsWriteLock`, as the fix's own
            // looks write them: the stop's restore never reads one between a write and its end.
            // Only around the write itself: the core queue is never waited for while holding it.
            var locked = false
            if case .dnsServers = step.target {
                locked = dnsWriteLock.lock(before: Date().addingTimeInterval(120))
                // Only in the network location the services were read in: in another, a service
                // of the same name is another service (0.4.4, `DNSFollow.inLocation`). Not written
                // now, its original stays on record and it is reported as not back.
                guard FixReading.networkLocation() == current.networkLocation else {
                    if locked { dnsWriteLock.unlock() }
                    log.write("dns-follow: the network location changed: a setting was not put back")
                    continue
                }
            }
            let made = carryOut(step, restoring: true, location: &location, owner: extras.browserOwner)
            if locked { dnsWriteLock.unlock() }
            if made { done.append(step.target) }
        }
        // Round 7: the SMB keys written back are read again for netbiosd's follow; one it wrote
        // over is written again (`HelperFixes.smbRewrites`), before anything is forgotten.
        let smbWritten = steps.filter { Helper.isSMBTarget($0.target) && done.contains($0.target) }
        if !smbWritten.isEmpty {
            let recorded = core.sync { self.record.originals.smbNamesAtRecording }
            verifySMBRestore(smbWritten, generic: generic, namesAtRecording: recorded, location: &location, owner: extras.browserOwner)
        }
        if HelperFixes.restoreRestartsLocationd(owed: owed, record: record, current: current, fixes: fixes) {
            let outcome = FixReading.restartLocationd()
            log.write("Location Services read as they were before in locationd's preferences and were not seen to take effect; "
                      + outcome.logText)
            location = .restartedAlone(outcome)
        }
        if !done.isEmpty { current = FixReading.facts(uplinkHasIPv4: current.uplinkHasIPv4, dns: dns, extras: extras) }
        // Forget only what reads as its original now (put back here, or back before): a setting
        // that still holds the helper's value keeps its original on record, to be tried again. So
        // do Location Services while their restart is owed.
        let stillOwed: Bool = core.sync {
            if self.fixState.tookBack(location) { self.saveFixes() }
            return self.fixState.locationRestartOwed
        }
        let back = HelperFixes.settled(record: record, current: current, fixes: fixes, locationRestartOwed: stillOwed)
        // Round 7: by label, never by value (`HelperFixes.conflictsLine`).
        if let line = HelperFixes.conflictsLine(restore.conflicts) { log.write("restore: changed by somebody since, left as they are: " + line) }
        if !back.isEmpty {
            core.sync {
                HelperFixes.forget(back, remaining: record, in: &self.record.originals)
                saveRecord()
            }
        }
        return done
    }

    /// Round 7: the SMB keys just written back (`written`, the restore's steps that were made) are
    /// read once a second for `HelperFixes.netbiosdFollow` after the last write; a key netbiosd
    /// wrote over (`HelperFixes.smbRewrites`: a form of the generic name or of a name at the
    /// recording instead of its original) is written again, each at most
    /// `HelperFixes.smbRewriteLimit` more times. Reads and writes only; the log names labels.
    private func verifySMBRestore(_ written: [FixStep], generic: String, namesAtRecording: SMBRecordingNames?,
                                  location: inout LocationAttempt, owner: String?) {
        var rewritten: [FixTarget: Int] = [:]
        var deadline = MonotonicClock.seconds() + HelperFixes.netbiosdFollow
        while MonotonicClock.seconds() < deadline {
            usleep(1_000_000)
            // Read within netbiosd's follow of the write: any other value is its doing.
            let again = HelperFixes.smbRewrites(written: written, found: FixReading.smbNames(), generic: generic,
                                                namesAtRecording: namesAtRecording, rewritten: rewritten, withinFollow: true)
            for step in again {
                rewritten[step.target, default: 0] += 1
                let made = carryOut(step, restoring: true, location: &location, owner: owner)
                log.write("restore: netbiosd wrote over \(step.target.label): written again (\(rewritten[step.target] ?? 0)/"
                          + "\(HelperFixes.smbRewriteLimit))" + (made ? "" : ", failed"))
            }
            if !again.isEmpty { deadline = MonotonicClock.seconds() + HelperFixes.netbiosdFollow }
        }
    }

    /// Carries one step out; `true` when it was made. A Location Services step is more than made or
    /// not (`LocationWrite.Result`): what it came to is left in `location`, for the pass to judge by.
    /// `restoring` says which pass asks, the fix or its restore: the two tell by different signs
    /// whether locationd's file is ahead of locationd, which is when a write is never undone
    /// (`LocationWrite.fileAhead`). The signs are read here, as they stand when the step is made.
    /// On the fixes queue.
    private func carryOut(_ step: FixStep, restoring: Bool, location: inout LocationAttempt, owner: String? = nil) -> Bool {
        // 0.4.6: a browser policy is the owner's preference, written as the owner. The fix's own
        // writes under the fixes' write lock, while the stop has not closed its gate (round 8,
        // `writeJudgedAtStop`): the stop's take-back judges them. Its restores are not gated.
        if case .browserPolicy = step.target {
            return restoring ? FixReading.execute046(step, owner: owner, log: log) : writeJudgedAtStop(step, owner: owner)
        }
        guard let command = HelperFixes.command(for: step) else { return false }
        guard case .locationServices(let on) = command else { return FixReading.execute(command, log: log) }
        let ahead: Bool = core.sync {
            LocationWrite.fileAhead(restoring: restoring, writing: on, restartOwed: self.fixState.locationRestartOwed,
                                    neverTook: self.fixState.locationNeverTook, agentReading: self.report?.locationServicesEnabled)
        }
        let result = FixReading.setLocationServices(on, fileAhead: ahead, log: log)
        location = .wrote(result)
        return result.made
    }

    /// After each zone change and every minute: the stored cities.
    func recheckFixes() {
        dispatchPrecondition(condition: .onQueue(core))
        // The router block (0.4.5): its rules and pf's reference, every minute while it is wanted
        // or on record (pf may have been flushed or disabled by someone else).
        if routerBlockConcerned { considerRouterBlock("a check every minute") }
        guard fixState.isWanted(.cityKeysRemoved) else { return }
        runFixes(reason: "a check of the stored cities", scope: .cities)
    }

    /// The IPv6 fix follows the network (`FixPlan.ipv6Decision`): looked at after every reading of
    /// the environment, acted on when the decision is to apply or to restore.
    func considerIPv6(_ environment: HelperEnvironment) {
        let wanted = fixState.isWanted(.ipv6OffOnPhysical)
        let applied = !record.originals.ipv6Modes.isEmpty
        guard wanted || applied else { return }
        let decision = FixPlan.ipv6Decision(hasGlobalIPv6: environment.globalIPv6OutsideTunnel,
                                            raPresent: environment.ipv6RouterAdvertisedOutsideTunnel,
                                            uplinkHasIPv4: environment.uplinkHasIPv4, applied: applied)
        // Acted on when the decision changes, not at every reading.
        guard decision != lastIPv6Decision else { return }
        lastIPv6Decision = decision
        switch decision {
        case .apply where wanted && fixState.status[.ipv6OffOnPhysical] != .cannotOnThisMac:
            runFixes(reason: "IPv6 can be turned off on this network", scope: .ipv6)
        case .restore:
            runFixes(reason: "this network has no IPv4: IPv6 back on", scope: .ipv6) { [weak self] in
                // Not back (a step failed or timed out, a setting could not be read): the decision
                // is not kept, so that the next reading asks again. On a network without IPv4 a
                // service left without IPv6 cuts the Mac off (review HR-2).
                guard let self = self, !self.record.originals.ipv6Modes.isEmpty else { return }
                self.lastIPv6Decision = nil
            }
        default:
            break
        }
    }

    /// Location Services, judged by their effect as the agent reads them (`HelperFixState.checkLocation`).
    func checkLocationFix() {
        guard let line = fixState.checkLocation(agentReading: report?.locationServicesEnabled, now: now) else { return }
        saveFixes()
        log.write(line)
    }
}

/// Reading and writing what the helper's fixes are about, as root. Blocking.
enum FixReading {
    /// The family of the Mac's model, read once (system_profiler takes a moment). Read from the
    /// fixes queue.
    static var family: String??

    /// What the fixes are about, as they stand now. Location Services are read from locationd's
    /// file, and where it cannot be read, from CoreLocation (`Helper.locationServicesReading`): the
    /// fix, its restore and the self-test read them alike.
    /// The services' DNS settings are read only when `dns` says so (the system DNS fix wanted or
    /// on record, 0.4.4): otherwise no more processes than before.
    /// With the DNS settings, the network location they were read in (`dnsLocation`).
    static func facts(uplinkHasIPv4: Bool, dns: Bool = false, extras: FixReadingExtras = .none) -> FixFacts {
        let locationServices = Helper.locationServicesReading()
        let cities = anyUserCities()
        let before = dns ? networkLocation() : nil
        let services = networkServices(dns: dns)
        let after = dns ? networkLocation() : nil
        var facts = FixFacts(locationServices: locationServices, automaticZone: nil, cityKeys: cities, networkServices: services,
                             uplinkHasIPv4: uplinkHasIPv4, names: names(), modelFamily: modelFamily(), regionFormat: nil,
                             ipconfigVerbose: ipconfigVerbose(), networkLocation: dnsLocation(before: before, after: after))
        // 0.4.5 (workstream B): ipconfig's Wi-Fi redaction and the network time server.
        facts.ipconfigHideWiFiInfo = ipconfigHideWiFiInfo()
        facts.timeServer = timeServer()
        // 0.4.6 (`Fixes046.swift`).
        read046(into: &facts, extras: extras)
        return facts
    }

    /// ipconfig's "HideWiFiInfo" in the same control preferences (0.4.5): `.absent` when the key
    /// is not set, `.flag` when it is a switch, `nil` when the preferences cannot be opened or the
    /// value is of another kind. [unverified: the key's effect on `ipconfig getsummary` on each
    /// macOS; the 0.4.5 spike read it on 15, 26 and 27]
    static func ipconfigHideWiFiInfo() -> FixValue? {
        guard let prefs = SCPreferencesCreate(nil, HelperNames.label as CFString, "com.apple.IPConfiguration.control.plist" as CFString) else {
            return nil
        }
        guard let value = SCPreferencesGetValue(prefs, "HideWiFiInfo" as CFString) else { return .absent }
        // A CFBoolean bridges to NSNumber.
        if let number = value as? NSNumber { return .flag(number.boolValue) }
        return nil
    }

    /// The network time servers' file as `TimeServer.reading` gives it: what any app reads, every
    /// server of it (0.4.5 spike P4: systemsetup names only the first); `nil` when it cannot be read.
    static func timeServer() -> String? {
        TimeServer.reading(fileText: try? String(contentsOfFile: TimeServer.file, encoding: .utf8))
    }

    /// Writes the network time servers' file back as recorded: systemsetup first, told the first
    /// server so that timed hears of a change, then the file itself replaced in one rename, root's,
    /// 0644, as the system keeps it. [unverified: whether timed rereads servers after the first
    /// from the file at once; it does at its next start]
    static func writeTimeServerFile(_ text: String, first: String?) -> Bool {
        if let first = first, let arguments = TimeServer.arguments(setting: first) {
            _ = Runner.run("/usr/sbin/systemsetup", arguments, timeout: 30)
        }
        let path = TimeServer.file
        let temporary = path + ".zonecloak"
        unlink(temporary)
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { return false }
        let bytes = Array(text.utf8)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let ok = written == bytes.count && fchown(fd, 0, 0) == 0 && fchmod(fd, 0o644) == 0 && fsync(fd) == 0
        close(fd)
        guard ok, rename(temporary, path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }

    /// Sets (or, with `nil`, removes) one key of IPConfiguration's control preferences, committed
    /// and applied as bootp's own tool does. [unverified: whether IPConfiguration rereads the key
    /// at once or at the next lease]
    static func setIPConfigurationControl(key: String, value: Bool?) -> Bool {
        guard let prefs = SCPreferencesCreate(nil, HelperNames.label as CFString, "com.apple.IPConfiguration.control.plist" as CFString),
              SCPreferencesLock(prefs, true) else { return false }
        defer { SCPreferencesUnlock(prefs) }
        let set: Bool
        if let on = value {
            set = SCPreferencesSetValue(prefs, key as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
        } else {
            set = SCPreferencesRemoveValue(prefs, key as CFString) || SCPreferencesGetValue(prefs, key as CFString) == nil
        }
        return set && SCPreferencesCommitChanges(prefs) && SCPreferencesApplyChanges(prefs)
    }

    /// The services with their DNS settings, as the system DNS fix reads them (0.4.4), and the
    /// network location they were read in (`dnsLocation`). Blocking.
    static func dnsReading(timeout: Double = 20, deadline: Date? = nil) -> (services: [FixFacts.NetworkService]?, location: String?) {
        let before = networkLocation()
        let services = networkServices(ipv6: false, dns: true, timeout: timeout, deadline: deadline)
        return (services, dnsLocation(before: before, after: networkLocation()))
    }

    /// The location a reading of the services was made in: read before and after it, and known
    /// only when both agree (networksetup lists and reads the services of the location current
    /// at each of its runs: a switch during the reading leaves it of no one location).
    private static func dnsLocation(before: String?, after: String?) -> String? {
        before == after ? before : nil
    }

    /// The current network location (0.4.4, the system DNS fix): the ID of the current set of the
    /// network preferences, the one System Settings' Location menu and `networksetup
    /// -switchtolocation` change. Never its name, which is the user's (the ID is never logged
    /// either). `nil` when it cannot be read. Read only: the preferences are neither locked nor
    /// written.
    static func networkLocation() -> String? {
        guard let prefs = SCPreferencesCreate(nil, HelperNames.label as CFString, nil) else { return nil }
        guard let set = SCNetworkSetCopyCurrent(prefs) else { return nil }
        let id: CFString? = SCNetworkSetGetSetID(set)
        guard let text = id.map({ $0 as String }), !text.isEmpty else { return nil }
        return text
    }

    /// The stored cities of every user's global preferences (the any-user domain, which root
    /// writes), each value as a binary property list; `nil` when one cannot be kept as such.
    static func anyUserCities() -> [FixFacts.CityKey: Data]? {
        var found: [FixFacts.CityKey: Data] = [:]
        for name in FixFacts.CityKey.names {
            guard let value = CFPreferencesCopyValue(name as CFString, kCFPreferencesAnyApplication, kCFPreferencesAnyUser,
                                                     kCFPreferencesAnyHost) else { continue }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { return nil }
            found[FixFacts.CityKey(scope: .anyUser, name: name)] = data
        }
        return found
    }

    /// The enabled network services, with whether each is physical (by its device) and, for the
    /// physical ones, its IPv6 configuration (unless `ipv6` is false) and, when `dns` says so, its
    /// DNS setting (0.4.4: servers set by hand, or none); `nil` when the list cannot be read.
    /// `timeout` bounds each tool (the stop's restore gives a short one).
    /// `deadline` bounds them all (the stop's restore, `DNSFollow.stopBudget`): a reading that
    /// cannot finish before it is no reading (`nil`), never one with a service missing.
    static func networkServices(ipv6: Bool = true, dns: Bool = false, timeout: Double = 20,
                                deadline: Date? = nil) -> [FixFacts.NetworkService]? {
        guard let first = DNSFollow.timeLimit(timeout, deadline: deadline) else { return nil }
        let list = Runner.run("/usr/sbin/networksetup", ["-listallnetworkservices"], timeout: first)
        guard let second = DNSFollow.timeLimit(timeout, deadline: deadline) else { return nil }
        let order = Runner.run("/usr/sbin/networksetup", ["-listnetworkserviceorder"], timeout: second)
        guard list.succeeded, order.succeeded else { return nil }
        let devices = NetworkSetupParse.devices(order.output)
        var services: [FixFacts.NetworkService] = []
        for service in NetworkSetupParse.services(list.output) where service.enabled {
            let physical = devices[service.name].map { EnvironmentParse.path(ofInterface: $0) == .physical } ?? false
            var mode: FixFacts.IPv6Mode?
            if physical && ipv6 {
                guard let limit = DNSFollow.timeLimit(timeout, deadline: deadline) else { return nil }
                let info = Runner.run("/usr/sbin/networksetup", ["-getinfo", service.name], timeout: limit)
                mode = info.succeeded ? NetworkSetupParse.ipv6Mode(getinfo: info.output) : nil
            }
            var setting: DNSSetting?
            if physical && dns {
                // The words decide, not the exit status: only "There aren't any DNS Servers set on"
                // alone, or addresses alone, are read (`NetworkSetupParse.dnsSetting`); an error, a
                // tool that did not end or did not start reads as unreadable, never as a setting.
                guard let limit = DNSFollow.timeLimit(timeout, deadline: deadline) else { return nil }
                let read = Runner.run("/usr/sbin/networksetup", NetworkSetupParse.dnsReadArguments(service: service.name), timeout: limit)
                setting = read.timedOut ? nil : NetworkSetupParse.dnsSetting(getDNSServers: read.output)
            }
            services.append(FixFacts.NetworkService(name: service.name, physical: physical, ipv6: mode, dns: setting))
        }
        return services
    }

    /// The computer's names (`ScutilParse.names`). scutil says that a name is not set on standard
    /// error, so both streams go to the parser (field review HELPER-SIP-2).
    static func names() -> FixFacts.Names? {
        func get(_ key: String) -> ScutilParse.Name {
            let result = Runner.run("/usr/sbin/scutil", ["--get", key])
            return result.timedOut ? .unreadable : ScutilParse.name(status: result.status, output: result.output, errors: result.errors, key: key)
        }
        return ScutilParse.names(computerName: get("ComputerName"), localHostName: get("LocalHostName"), hostName: get("HostName"))
    }

    static func modelFamily() -> String? {
        if let known = family { return known }
        let result = Runner.run("/usr/sbin/system_profiler", ["SPHardwareDataType"], timeout: 30)
        let name = result.succeeded ? SystemProfilerParse.modelName(result.output) : nil
        family = .some(name)
        return name
    }

    /// IPConfiguration's verbose switch from its control preferences (bootp's
    /// IPConfigurationControlPrefs.c: SCPreferences "com.apple.IPConfiguration.control.plist",
    /// key "Verbose", absent is off).
    static func ipconfigVerbose() -> Bool? {
        guard let prefs = SCPreferencesCreate(nil, HelperNames.label as CFString, "com.apple.IPConfiguration.control.plist" as CFString) else {
            return nil
        }
        return SystemPrefsParse.ipconfigVerbose(SCPreferencesGetValue(prefs, "Verbose" as CFString))
    }

    /// Carries one command out; `true` when the tool (or the preferences) said it took. The
    /// setting is read again afterwards in any case: that is the verification, except for Location
    /// Services, whose file says nothing about locationd (`setLocationServices`).
    static func execute(_ command: FixCommand, log: HelperLog, timeout: Double = 30) -> Bool {
        switch command {
        case .run(let path, let arguments):
            return Runner.run(path, arguments, timeout: timeout).succeeded
        case .ipconfigControl(let key, let value):
            return setIPConfigurationControl(key: key, value: value)
        case .locationServices(let on):
            // The passes go through `Helper.carryOut`, which knows whether the file is ahead of
            // locationd; asked here, nothing says so, and the write is undone where nothing stops.
            return setLocationServices(on, fileAhead: false, log: log).made
        case .timeServerFile(let text, let first):
            return writeTimeServerFile(text, first: first)
        case .cityKey(let name, let value):
            var plist: CFPropertyList?
            if let data = value {
                guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return false }
                plist = object as AnyObject
            }
            CFPreferencesSetValue(name as CFString, plist, kCFPreferencesAnyApplication, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
            return CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
        }
    }

    /// Location Services on or off, for the fix and for taking it back: written as locationd's own
    /// account, then locationd restarted so that it reads the write. What the two came to is
    /// `LocationWrite.finish`'s to say: where nothing could be stopped, locationd runs on with the
    /// old setting, and the write is undone so that the file says what locationd holds (the two
    /// values of a step are the two states of the switch, so the old one is the other one).
    /// Not so where the file was ahead of locationd before the write (`fileAhead`, as
    /// `LocationWrite.fileAhead` says): the value written is then the one locationd holds, and the
    /// write stands, with a restart still owed.
    /// Logged in words only. For the fix, the agent's reading within ten seconds then says whether
    /// it took effect.
    static func setLocationServices(_ on: Bool, fileAhead: Bool, log: HelperLog) -> LocationWrite.Result {
        guard writeLocationPreference(on) else {
            log.write("Location Services: " + LocationWrite.Result.notWritten.logText)
            return .notWritten
        }
        let restart = restartLocationd()
        let result = LocationWrite.finish(restart: restart, fileAhead: fileAhead) { writeLocationPreference(!on) }
        log.write("Location Services: the write took; " + restart.logText + "; " + result.logText)
        return result
    }

    /// The switch in locationd's host preferences, written as locationd's own account, which owns
    /// them (`defaults -currentHost` writes the file `locationServicesFromFile` reads); `true`
    /// when the tool said it took.
    private static func writeLocationPreference(_ on: Bool) -> Bool {
        Runner.run("/usr/bin/sudo", ["-u", LocationdRestart.account, "/usr/bin/defaults", "-currentHost", "write",
                                     "com.apple.locationd", "LocationServicesEnabled", "-int", on ? "1" : "0"], timeout: 20).succeeded
    }

    /// Restarts locationd so that it reads the setting just written (`LocationdRestart`): the pid
    /// launchd names, checked to be locationd's program run by locationd's account, SIGKILL, and
    /// launchd starts it again. Not `launchctl kickstart -k`, which macOS refuses for critical
    /// system processes since 14.4. Blocking: up to `LocationdRestart.wait` seconds after the kill.
    /// [需核实: that root's SIGKILL reaches locationd on 27 with SIP on, as NIST's rule has it for
    /// 15, and that locationd reads the key again when launchd starts it]
    static func restartLocationd() -> LocationdRestart.Outcome {
        let account = locationdAccount()
        let before = locationdService(account: account)
        let pid: Int32
        switch before.service {
        case .unknown: return .unknown
        case .notRunning: return .notRunning
        case .running(let running): pid = running
        }
        guard LocationdRestart.mayKill(pid: pid, path: ProcessTable.path(pid), uid: ProcessTable.runState(pid)?.uid, accountUID: account,
                                       launchdProgram: before.program) else { return .notLocationd }
        // A process that ended between the look and the signal (ESRCH) is started again by launchd
        // all the same.
        guard kill(pid, SIGKILL) == 0 || errno == ESRCH else { return .refused }
        let deadline = Date().addingTimeInterval(LocationdRestart.wait)
        repeat {
            usleep(useconds_t(LocationdRestart.interval * 1_000_000))
            if LocationdRestart.isBack(killed: pid, now: locationdService(account: account).service) { return .restarted }
        } while Date() < deadline
        return .notBack
    }

    /// The uid of locationd's account; `nil` when there is none of that name.
    private static func locationdAccount() -> UInt32? {
        guard let entry = getpwnam(LocationdRestart.account) else { return nil }
        return entry.pointee.pw_uid
    }

    /// What launchd says about locationd (`launchctl print`, as root), and the program it runs for
    /// it. Its output names no value of the user's; it is parsed, never logged. launchctl(1) calls
    /// that output no API: where it cannot be read, the process table says whether locationd runs.
    private static func locationdService(account: UInt32?) -> (service: LaunchctlParse.Service, program: String?) {
        let result = Runner.run("/bin/launchctl", ["print", LocationdRestart.target], timeout: 10)
        let service: LaunchctlParse.Service = result.timedOut ? .unknown : LaunchctlParse.service(status: result.status, output: result.output)
        guard service == .unknown else { return (service, LaunchctlParse.program(result.output)) }
        // Every process whose kernel name is locationd's, with its path: one that cannot be told
        // to be locationd or not makes the answer "unknown", never "not running"
        // (`LocationdRestart.service(inTable:)`).
        guard let table = ProcessTable.list() else { return (.unknown, nil) }
        var seen: [LocationdRestart.Seen] = []
        for process in table where process.name == "locationd" {
            // The path first: a process gone since the list was read then has neither a path nor
            // a run state, and is left out; one still there without a readable path is kept, as
            // doubtful. A zombie reads as gone too and is left out, which is right, as it runs
            // nothing: `runState` asks proc_pidinfo without its zombie lookup (argument 0), and
            // the kernel then answers "no such process" for one.
            let path = ProcessTable.path(process.pid)
            guard ProcessTable.runState(process.pid) != nil else { continue }
            seen.append(LocationdRestart.Seen(pid: process.pid, uid: process.uid, path: path))
        }
        return (LocationdRestart.service(inTable: seen, accountUID: account), nil)
    }
}
