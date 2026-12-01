import Darwin
import Foundation
import ZCCore
import ZCMac

/// The freeze executor (spec v2 §3): FreezeScope v2 over the process table, SIGSTOP in two passes
/// with the run state verified, a watcher while frozen, and the thaw by (pid, start) records.
///
/// - Every process is recorded (in the record, saved) before it gets SIGSTOP: a helper that dies
///   between the two leaves a record that the next start continues, never a stopped process
///   nothing knows about.
/// - While frozen, a watcher every 200 ms looks only for new pids (one sysctl) and runs a pass when
///   there are any; the agent's launch hints run a pass at once. Every second the recorded
///   processes are looked at again: one that runs although the helper stopped it was let go on by
///   another program (any process of the same user may send SIGCONT); it is stopped again, counted
///   and logged. The freeze is best effort against an app that wants to escape it.
/// - The thaw continues exactly the recorded processes whose start time still matches.
/// - Nothing of other users and never pid 1: FreezeScope's rules, with the owner recorded at install.
extension Helper {
    /// The rules of a freeze on this table: the protected apps, the owner, and what is never
    /// stopped (ZoneCloak, the helper, the running VPN clients' bundles, their cores by name, and
    /// the coalitions of their main processes).
    func freezeRules(_ entries: [ProcessEntry]) -> FreezeRules {
        let bundles = ClientIdentity.clientBundles(table: entries, bundleID: { self.bundleIdentifier($0) })
        let mains = Set(bundles.compactMap { bundle in
            bundleExecutableName(bundle).map { BundleInfo.executablePath(bundle: bundle, name: $0) }
        })
        let coalitions = ClientIdentity.excludedCoalitions(table: entries, clientMainExecutables: mains, protectedApps: record.protectedApps)
        return FreezeRules(apps: record.protectedApps, consoleUID: owner, excludedPathPrefixes: [HelperNames.appBundle, HelperNames.binary] + bundles,
                           excludedNames: FreezeScope.clientCoreNames, excludedCoalitions: coalitions)
    }

    /// Stops every process of the protected apps that is not stopped yet: one pass, then, when it
    /// sent any signal, a second a moment later for what the first missed (children forked while
    /// their parent was being stopped) and for what has not stopped yet.
    func freeze() {
        guard owner != 0, !record.protectedApps.isEmpty || !record.frozen.isEmpty else { return }
        let first = table.read()
        let rules = freezeRules(first)
        let sent = stopPass(FreezeScope.replan(FreezePlan(records: record.frozen, rules: rules), after: first), table: first)
        guard sent > 0 else {
            noteWebContent(first)
            return
        }
        // A stop takes effect when the process's threads next run: a moment, not at once.
        usleep(20_000)
        let second = table.read()
        let plan = FreezeScope.replan(FreezePlan(records: record.frozen, rules: rules), after: second)
        if plan.records.contains(where: { !ProcessTable.isHeld($0.pid, start: $0.startTime) }) { stopPass(plan, table: second) }
        noteWebContent(second)
    }

    /// Records the plan's processes (and forgets recorded ones that are gone), saves, then stops
    /// those that run. Returns how many it sent SIGSTOP.
    @discardableResult
    private func stopPass(_ plan: FreezePlan, table entries: [ProcessEntry]) -> Int {
        let present = Set(entries.map(\.key))
        var merged = record.frozen.filter { present.contains($0.key) }
        let known = Set(merged.map(\.key))
        let newcomers = plan.records.filter { !known.contains($0.key) }
        merged += newcomers
        if merged != record.frozen {
            record.frozen = merged
            saveRecord()
        }
        var sent = 0
        for target in plan.records where !ProcessTable.isHeld(target.pid, start: target.startTime) {
            if ProcessTable.signal(SIGSTOP, pid: target.pid, start: target.startTime, owner: owner) { sent += 1 }
        }
        if !newcomers.isEmpty { log.write("froze \(newcomers.count) processes (\(plan.byApp.count) apps)") }
        return sent
    }

    /// Every second while frozen: a recorded process that was seen stopped and runs again was let go
    /// on by another program; it is stopped again and counted. One not seen stopped yet only gets
    /// its SIGSTOP again.
    func recheckFrozen() {
        var resumed = 0
        for target in record.frozen {
            guard let state = ProcessTable.runState(target.pid), state.start == target.startTime else { continue }
            if state.status == ProcessTable.stopped || state.status == ProcessTable.zombie {
                stoppedSeen.insert(target.key)
                continue
            }
            if ProcessTable.signal(SIGSTOP, pid: target.pid, start: target.startTime, owner: owner), stoppedSeen.remove(target.key) != nil {
                resumed += 1
            }
        }
        if resumed > 0 {
            resumedByOthers += resumed
            log.write("\(resumed) frozen processes were resumed by another program and stopped again (\(resumedByOthers) since the start)")
        }
    }

    /// The 200 ms watcher runs while frozen with apps to protect.
    func updateWatcher() {
        let wanted = lock.frozen && !record.protectedApps.isEmpty && owner != 0
        if wanted, watchTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: core)
            timer.schedule(deadline: .now() + 0.2, repeating: 0.2, leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in
                guard let self = self, self.lock.frozen, self.table.hasNewcomers() else { return }
                self.freeze()
            }
            timer.resume()
            watchTimer = timer
        } else if !wanted, let timer = watchTimer {
            timer.cancel()
            watchTimer = nil
        }
    }

    /// The user the recorded processes were stopped as: the owner on record. At the start, after the
    /// helper was installed again by another user, that is still the earlier owner until the
    /// records are let go.
    var frozenOwner: UInt32 { record.ownerUID ?? owner }

    /// Continues every recorded process that is still the one stopped, and forgets the records.
    func thawAll(reason: String) {
        guard !record.frozen.isEmpty else { return }
        let entries = table.read()
        let due = Set(FreezeScope.thawTargets(record.frozen, in: entries))
        var count = 0
        for target in record.frozen where due.contains(target.pid) {
            if ProcessTable.signal(SIGCONT, pid: target.pid, start: target.startTime, owner: frozenOwner) { count += 1 }
        }
        record.frozen = []
        stoppedSeen = []
        saveRecord()
        log.write("thawed \(count) processes: \(reason)")
    }

    /// Continues the processes of apps that are no longer protected.
    func thawUnprotected() {
        let protected = Set(record.protectedApps.map { $0.bundleID.lowercased() })
        let leaving = record.frozen.filter { !protected.contains($0.bundleID.lowercased()) }
        guard !leaving.isEmpty else { return }
        let entries = table.read()
        let due = Set(FreezeScope.thawTargets(leaving, in: entries))
        for target in leaving where due.contains(target.pid) {
            ProcessTable.signal(SIGCONT, pid: target.pid, start: target.startTime, owner: frozenOwner)
        }
        record.frozen.removeAll { !protected.contains($0.bundleID.lowercased()) }
        saveRecord()
        log.write("continued \(due.count) processes of apps no longer protected")
    }

    /// A protected app's main process whose coalition cannot be read: its web content cannot be
    /// told apart and keeps running while the app is frozen ("cannot be hidden on this Mac").
    private func noteWebContent(_ entries: [ProcessEntry]) {
        let mains = Set(record.protectedApps.compactMap(\.resolvedExecutable).map { $0.lowercased() })
        let blind = entries.contains { entry in
            entry.uid == owner && entry.executablePath.map { mains.contains($0.lowercased()) } == true && (entry.coalition ?? 0) == 0
        }
        if blind != webContentNotFrozen {
            webContentNotFrozen = blind
            if blind { log.write("a protected app's coalition cannot be read: its web content is not frozen with it") }
        }
    }

    // MARK: Bundles

    /// A bundle's identifier from its Info.plist, read again only when the file changed.
    func bundleIdentifier(_ bundle: String) -> String? {
        bundleFacts(bundle).id
    }

    func bundleExecutableName(_ bundle: String) -> String? {
        bundleFacts(bundle).executable
    }

    private func bundleFacts(_ bundle: String) -> (id: String?, executable: String?) {
        var info = Darwin.stat()
        let path = bundle + "/Contents/Info.plist"
        guard lstat(path, &info) == 0 else { return (nil, nil) }
        let stamp = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec).\(info.st_ino).\(info.st_size)"
        if let cached = bundleIDs[bundle], cached.stamp == stamp { return (cached.id, cached.executable) }
        let read = RootFiles.bundleInfo(bundle)
        if bundleIDs.count > 512 { bundleIDs.removeAll() }
        bundleIDs[bundle] = (stamp, read.identifier, read.executable)
        return (read.identifier, read.executable)
    }
}
