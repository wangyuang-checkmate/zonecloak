import Darwin
import Foundation
import SystemConfiguration
import ZCCore

/// The helper's fixes executor (spec v2 §1 and §3): read what the fixes are about, record each
/// original first (`HelperOriginals`, saved before anything changes), carry the steps out, read
/// again to verify, report. Taking fixes back is three-way (`FixPlan.restore` over the record the
/// originals give). A fix that did not take is not tried again until an administrator asks for the
/// fixes again: the checks after each zone change and every minute look only at fixes that took
/// (a stored city the system wrote again is removed again) or wait for their moment (IPv6).
///
/// Runs on the fixes queue; the record and the fixes' state are touched on the core queue only
/// (`core.sync` from here; the core queue never waits for this one).
extension Helper {
    /// Which fixes one run looks at.
    enum FixScope {
        /// An administrator asked: every wanted fix, those that did not take before included.
        case admin
        /// The helper started (a fresh install, an update, a macOS update): every wanted fix but
        /// those that cannot be done on this Mac.
        case start
        /// After a zone change and every minute: the stored cities, which the system writes again
        /// when the zone changes. Nothing else is applied again: a fix is never looped.
        case cities
        /// The network changed what IPv6 should be (`FixPlan.ipv6Decision`).
        case ipv6
    }

    /// Applies the wanted fixes of the helper's in `scope` and takes back those no longer wanted.
    func runFixes(reason: String, scope: FixScope, completion: (() -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(core))
        guard !fixesRunning else {
            // One run at a time. An administrator's request, the check at the start and a change of
            // what IPv6 should be follow the run under way: each happens once (`fixesAtStart`,
            // `lastIPv6Decision`), and dropped, it would not come again (IPv6 left off on a network
            // without IPv4 cuts the Mac off). The check of the stored cities is made by the next one.
            switch scope {
            case .admin, .start, .ipv6:
                core.asyncAfter(deadline: .now() + 1) { self.runFixes(reason: reason, scope: scope, completion: completion) }
            case .cities:
                completion?()
            }
            return
        }
        fixesRunning = true
        let wanted = Set(fixState.wanted).intersection(HelperFixes.helperFixes)
        let possible = wanted.filter { fixState.status[$0] != .cannotOnThisMac }
        let tryable: Set<FixID>
        switch scope {
        case .admin: tryable = wanted
        case .start: tryable = possible
        case .cities: tryable = possible.intersection([.cityKeysRemoved])
        case .ipv6: tryable = possible.intersection([.ipv6OffOnPhysical])
        }
        let environment = self.environment?.value
        let ipv6Applied = !record.originals.ipv6Modes.isEmpty
        let ipv6 = environment.map {
            FixPlan.ipv6Decision(hasGlobalIPv6: $0.globalIPv6OutsideTunnel, uplinkHasIPv4: $0.uplinkHasIPv4, applied: ipv6Applied)
        } ?? .leave
        let previous = fixState.status
        let takesBackUnwanted: Bool
        switch scope {
        case .admin, .start: takesBackUnwanted = true
        case .cities, .ipv6: takesBackUnwanted = false
        }
        log.write("fixes: \(reason)")
        fixesQueue.async { [self] in
            let uplink = environment?.uplinkHasIPv4 ?? false
            var apply = tryable
            if ipv6 != .apply { apply.remove(.ipv6OffOnPhysical) }
            let facts = FixReading.facts(uplinkHasIPv4: uplink)
            let steps = FixPlan.plan(current: facts, wanted: apply, exitCountry: nil)
            let blockers = FixPlan.blockers(current: facts, wanted: apply, exitCountry: nil)
            // Record before write.
            let doable: [FixStep] = core.sync {
                if HelperFixes.keepOriginals(of: steps, facts: facts, in: &record.originals, at: now) { saveRecord() }
                return HelperFixes.originalsKept(for: steps, in: record.originals)
            }
            var carried: [FixStep] = []
            for step in doable {
                guard let command = HelperFixes.command(for: step) else { continue }
                if FixReading.execute(command) { carried.append(step) }
            }
            var after = carried.isEmpty ? facts : FixReading.facts(uplinkHasIPv4: uplink)
            let remaining = FixPlan.plan(current: after, wanted: apply, exitCountry: nil)

            // What is no longer wanted goes back (what is wanted changes only by an administrator's
            // word, so only then and at the start), and IPv6 at once on a network without IPv4.
            var back: Set<FixID> = takesBackUnwanted ? Set(HelperFixes.helperFixes).subtracting(wanted) : []
            if ipv6 == .restore { back.insert(.ipv6OffOnPhysical) }
            let restored = back.isEmpty ? [] : takeBack(back, current: &after)

            core.sync {
                for fix in tryable {
                    if fix == .ipv6OffOnPhysical && !apply.contains(fix) {
                        // Waiting for its moment, or applied and left as it is.
                        fixState.status[fix] = record.originals.ipv6Modes.isEmpty ? .pending : .applied
                        continue
                    }
                    let state = HelperFixes.status(of: fix, remaining: remaining, blockers: blockers, carriedOut: carried)
                    if HelperFixes.cityKeysReturned(fix: fix, before: previous[fix], steps: steps) {
                        fixState.cityKeysReturned = true
                        log.write("a stored city came back and was removed again")
                    }
                    if fix == .locationServicesOff, state == .pending { fixState.locationWrittenAt = now }
                    if fixState.status[fix] != state { log.write("fix \(fix.rawValue): \(state.rawValue)") }
                    fixState.status[fix] = state
                }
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
        fixesQueue.async { [self] in
            var current = FixReading.facts(uplinkHasIPv4: environment?.uplinkHasIPv4 ?? false)
            let chosen = fixes ?? Set(HelperFixes.helperFixes)
            _ = takeBack(chosen, current: &current)
            let left: [FixTarget] = core.sync {
                let remaining = HelperFixes.fixRecord(originals: record.originals, current: current)
                let plan = FixPlan.restore(record: remaining, current: current, fixes: chosen)
                let changedSince = plan.conflicts.map(\.target)
                if !changedSince.isEmpty {
                    let back = HelperFixes.settled(record: remaining, current: current, fixes: chosen)
                    HelperFixes.forget(back + changedSince, remaining: remaining, in: &record.originals)
                    saveRecord()
                }
                return plan.steps.map(\.target) + plan.unreadable
            }
            core.async { completion(left) }
        }
    }

    /// Three-way: each recorded setting that still holds the helper's value gets its original back;
    /// those back as they were are forgotten. Returns the targets put back. On the fixes queue.
    private func takeBack(_ fixes: Set<FixID>, current: inout FixFacts) -> [FixTarget] {
        let record = core.sync { HelperFixes.fixRecord(originals: self.record.originals, current: current) }
        let restore = FixPlan.restore(record: record, current: current, fixes: fixes)
        var done: [FixTarget] = []
        for step in restore.steps {
            guard let command = HelperFixes.command(for: step), FixReading.execute(command) else { continue }
            done.append(step.target)
        }
        if !done.isEmpty { current = FixReading.facts(uplinkHasIPv4: current.uplinkHasIPv4) }
        // Forget only what reads as its original now (put back here, or back before): a setting
        // that still holds the helper's value keeps its original on record, to be tried again.
        let back = HelperFixes.settled(record: record, current: current, fixes: fixes)
        if !restore.conflicts.isEmpty { log.write("\(restore.conflicts.count) settings were changed by somebody since: left as they are") }
        if !back.isEmpty {
            core.sync {
                HelperFixes.forget(back, remaining: record, in: &self.record.originals)
                saveRecord()
            }
        }
        return done
    }

    /// After each zone change and every minute: the stored cities.
    func recheckFixes() {
        dispatchPrecondition(condition: .onQueue(core))
        guard fixState.isWanted(.cityKeysRemoved) else { return }
        runFixes(reason: "a check of the stored cities", scope: .cities)
    }

    /// The IPv6 fix follows the network (`FixPlan.ipv6Decision`): looked at after every reading of
    /// the environment, acted on when the decision is to apply or to restore.
    func considerIPv6(_ environment: HelperEnvironment) {
        let wanted = fixState.isWanted(.ipv6OffOnPhysical)
        let applied = !record.originals.ipv6Modes.isEmpty
        guard wanted || applied else { return }
        let decision = FixPlan.ipv6Decision(hasGlobalIPv6: environment.globalIPv6OutsideTunnel, uplinkHasIPv4: environment.uplinkHasIPv4,
                                            applied: applied)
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

    /// Location Services, judged by their effect as the agent reads them (`HelperFixes.locationCheck`).
    func checkLocationFix() {
        guard fixState.isWanted(.locationServicesOff) else { return }
        let current = fixState.status[.locationServicesOff]
        guard let state = HelperFixes.locationCheck(current: current, writtenAt: fixState.locationWrittenAt,
                                                    agentReading: report?.locationServicesEnabled, now: now), state != current else { return }
        fixState.status[.locationServicesOff] = state
        if state != .pending { fixState.locationWrittenAt = nil }
        saveFixes()
        log.write("fix locationServicesOff: \(state.rawValue)")
    }
}

/// Reading and writing what the helper's fixes are about, as root. Blocking.
enum FixReading {
    /// The family of the Mac's model, read once (system_profiler takes a moment).
    private static var family: String??

    static func facts(uplinkHasIPv4: Bool) -> FixFacts {
        FixFacts(locationServices: Helper.locationServicesFromFile(), automaticZone: nil, cityKeys: anyUserCities(),
                 networkServices: networkServices(), uplinkHasIPv4: uplinkHasIPv4, names: names(), modelFamily: modelFamily(),
                 regionFormat: nil, ipconfigVerbose: ipconfigVerbose())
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
    /// physical ones, its IPv6 configuration; `nil` when the list cannot be read.
    static func networkServices() -> [FixFacts.NetworkService]? {
        let list = Runner.run("/usr/sbin/networksetup", ["-listallnetworkservices"])
        let order = Runner.run("/usr/sbin/networksetup", ["-listnetworkserviceorder"])
        guard list.succeeded, order.succeeded else { return nil }
        let devices = NetworkSetupParse.devices(order.output)
        var services: [FixFacts.NetworkService] = []
        for service in NetworkSetupParse.services(list.output) where service.enabled {
            let physical = devices[service.name].map { EnvironmentParse.path(ofInterface: $0) == .physical } ?? false
            var mode: FixFacts.IPv6Mode?
            if physical {
                let info = Runner.run("/usr/sbin/networksetup", ["-getinfo", service.name])
                mode = info.succeeded ? NetworkSetupParse.ipv6Mode(getinfo: info.output) : nil
            }
            services.append(FixFacts.NetworkService(name: service.name, physical: physical, ipv6: mode))
        }
        return services
    }

    static func names() -> FixFacts.Names? {
        func get(_ key: String) -> ScutilParse.Name {
            let result = Runner.run("/usr/sbin/scutil", ["--get", key])
            return result.timedOut ? .unreadable : ScutilParse.name(status: result.status, output: result.output, key: key)
        }
        guard case .set(let computer) = get("ComputerName"), case .set(let local) = get("LocalHostName") else { return nil }
        switch get("HostName") {
        case .set(let host): return FixFacts.Names(computerName: computer, localHostName: local, hostName: host)
        case .notSet: return FixFacts.Names(computerName: computer, localHostName: local, hostName: nil)
        case .unreadable: return nil
        }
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
    /// setting is read again afterwards in any case: that is the verification.
    static func execute(_ command: FixCommand) -> Bool {
        switch command {
        case .run(let path, let arguments):
            return Runner.run(path, arguments, timeout: 30).succeeded
        case .locationServices(let on):
            // As locationd's own account, which owns its preferences, then locationd restarted so
            // that it reads them [需核实: with SIP on the restart may be refused; the agent's
            // reading within ten seconds decides].
            let write = Runner.run("/usr/bin/sudo", ["-u", "_locationd", "/usr/bin/defaults", "-currentHost", "write", "com.apple.locationd",
                                                     "LocationServicesEnabled", "-int", on ? "1" : "0"], timeout: 20)
            _ = Runner.run("/bin/launchctl", ["kickstart", "-k", "system/com.apple.locationd"], timeout: 20)
            return write.succeeded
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
}
