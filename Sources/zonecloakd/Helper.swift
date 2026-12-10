import Darwin
import Foundation
import ZCCore
import ZCMac

/// The time that runs through sleep (`ContinuousClock`, macOS 13): the age of the agent's report
/// keeps growing while the Mac sleeps, so a report from before a long sleep counts as old.
struct MonotonicClock {
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant

    init() {
        origin = clock.now
    }

    /// Seconds since the helper started.
    func now() -> Double {
        let parts = origin.duration(to: clock.now).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// The root helper (spec v2 §3). All of its state lives on one serial queue (`core`); blocking
/// work (the system's tools, the zone writer, the fixes, authorisation) runs on queues of its own
/// and hands its result back to `core`. Every decision is `HelperLoop.decide`, made again at every
/// event: the agent's report, the one second timer, a change of the zone link, of the network, of
/// power, of the console user, an administrator's request.
final class Helper {
    enum Mode {
        /// Started by launchd: listens, watches, decides.
        case daemon
        /// `admin` with no helper running: carries one request out and ends.
        case offline
    }

    let mode: Mode
    let core = DispatchQueue(label: "dev.lumen.helper.core")
    /// Replaced when a reading is stuck (`refreshFacts`): the tools it runs have no time limit of
    /// their own.
    var factsQueue = DispatchQueue(label: "dev.lumen.helper.facts")
    let writerQueue = DispatchQueue(label: "dev.lumen.helper.writer")
    let fixesQueue = DispatchQueue(label: "dev.lumen.helper.fixes")
    let selfTestQueue = DispatchQueue(label: "dev.lumen.helper.selftest")
    let log = HelperLog()
    let clock = MonotonicClock()
    let table = ProcessTable()

    // MARK: Kept on disk

    var record = HelperRecord()
    var fixState = HelperFixState()

    // MARK: In memory

    /// The agent's cdhash, as the installer pinned it; `nil` when there is none of the right form.
    var pin: String?
    /// The user the helper serves.
    var owner: uid_t = 0
    var ownerHome = "/var/empty"
    var lock = LockState.fresh(at: Date().timeIntervalSince1970)
    var report: AgentReport?
    var reportAt: Double?
    var nodeGuard = NodeEpochGuard()
    var lastSubmission: ExitProposalSubmission?
    var lastVerdict: HelperVerdict?
    var environment: (value: HelperEnvironment, at: Double)?
    var resolverOwnerIsClient: Bool?
    /// The system's DNS servers as the last reading of the environment found them (`refreshFacts`);
    /// `nil` before the first one. Addresses: compared with the agent's probe, never logged.
    var readDNSServers: [String]?
    var locationServicesFile: Bool?
    var linkText: String?
    var power: HelperPower = .awake
    var session = HelperSessionState()
    var lastChange: Timestamp?
    /// A zone write (or the restore) is under way: the apps stay frozen for it.
    var transition = false
    /// The restore holds the apps frozen whatever the lock says (protection may be off by then).
    var holdFrozen = false
    var writtenZone: ZoneID?
    var writeFailedAt: Double?
    /// The zone guard's alarm as the last decision gave it: what the status says to the window.
    var guardAlarm = false
    /// The names `systemsetup -listtimezones` gives; `nil` until read.
    var listedZones: [String]?
    var catalog = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
    var preboot = PrebootState.unreadable
    var selfTest: HelperSelfTest?
    var selfTestAt: Double?
    var webContentNotFrozen = false
    /// Processes the helper stopped that something else let go on, since the start.
    var resumedByOthers = 0
    /// The frozen processes seen in the stopped state: one of them running again was let go on.
    var stoppedSeen: Set<ProcKey> = []
    var factsRunning = false
    var factsAgain = false
    var factsStartedAt: Double?
    /// Counts the readings started: the result of one given up as stuck is not taken.
    var factsGeneration = 0
    var fixesRunning = false
    var lastIPv6Decision: FixPlan.IPv6Decision?
    /// The fixes are checked once the first reading of the environment is in (spec v2 §1: at every
    /// start of the helper).
    var fixesAtStart = true
    var authorizing = false
    var timers: [DispatchSourceTimer] = []
    var watchTimer: DispatchSourceTimer?
    var thawTimer: DispatchSourceTimer?
    var events: SystemEvents?
    var server: XPCServer?
    /// The Info.plist identifiers of bundles, by path and the file's change time.
    var bundleIDs: [String: (stamp: String, id: String?, executable: String?)] = [:]
    var lastDecisionText = ""
    /// The exit the last decision went by (`LockExit`), for the status.
    var composedExit: ExitState = .unconfirmed

    // MARK: Updates (0.4.0, `Updater.swift`)

    /// The examination of a submitted update and the update job's start: blocking file work.
    let updateQueue = DispatchQueue(label: "dev.lumen.helper.update")
    /// A submission is being examined or its job started: a second one is refused.
    var updateBusy = false
    /// The marker this helper found when it started, while it stands for an update under way.
    var startedUnderMarker: UpdateMarker?
    /// `HelperUpdate.onProbation`, as `settleUpdate` last found it.
    var updateProbation = false
    /// The trust the provenance is checked with: the published one, or the test trust root.
    var updateTrust = SigstoreTrust.production
    var testTrustInUse = false
    /// The stages of updates that are over have been removed (once per update).
    var stagesClean = false

    // MARK: Location Services read on again (0.4.0)

    var locationRetry = LocationRetry()

    // MARK: A VPN client's system daemon (0.4.0, `Facts.swift`)

    /// What the last reading of the environment found about the processes that answer DNS.
    var daemonVPN: DaemonVPNHelperFacts?

    // MARK: The system DNS following the VPN (0.4.4, `SystemDNS.swift`)

    /// The sockets on port 53 as the last reading of the environment found them. Addresses of this
    /// Mac's own: compared, never logged.
    var resolverListeners: [ResolverListener] = []
    /// What `DNSFollow.decide` keeps between looks, in memory only: after a start the conditions
    /// settle anew.
    var dnsFollowMemory = DNSFollowMemory()
    /// A look is under way on the fixes queue; one asked for meanwhile follows it.
    var dnsFollowRunning = false
    var dnsFollowAgain = false
    /// The last line logged about the fix: a look that decides the same says nothing.
    var lastDNSFollowLine: String?
    /// The agent's fake-IP word on the DNS in effect, as the last report gave it: a new word is
    /// looked at at once, so that a target is not left unverified until the next reading.
    var lastDNSFollowWord: Bool?
    /// The next look, when one is due before the next reading (`finishDNSFollow`).
    var dnsFollowDue: DispatchWorkItem?
    /// Held while the fix's settings are written, and by the stop's restore from before it reads
    /// them until it has put them back: the stop never reads them between a write and its end.
    /// Taken with a time limit everywhere (`lock(before:)`).
    let dnsWriteLock = NSLock()
    /// Closed by the stop's restore: no apply write of the fix's starts after it (`SystemDNS.swift`).
    let dnsWriteGate = DNSWriteGate()

    // MARK: The local-network fixes (0.4.5, `LocalNetworkFixes.swift`)

    /// Failed applies of the router block in a row, and the end of the hold that enough of them
    /// start. In memory only.
    var routerBlockFailures = 0
    var routerBlockHoldUntil: Timestamp?
    var lastRouterBlockLine: String?
    /// The leak test's answer: whether the physical router gave a public address to NAT-PMP's
    /// request (never the address), and the network it was asked on.
    var routerAnswers: Bool?
    var routerProbeSignature: NetworkSignature?
    /// The network the router block was last looked at on (a look at every change of it).
    var routerBlockLookedAt: NetworkSignature?
    var routerBlockLooked = false
    /// What `LeasePin.decide` keeps between looks, in memory only.
    var leasePinMemory = LeasePinMemory()
    var leasePinRunning = false
    var leasePinAgain = false
    var lastLeasePinLine: String?
    var leasePinDue: DispatchWorkItem?
    /// Held while the pin's setup is written, and by the stop's restore (as `dnsWriteLock`).
    let leaseWriteLock = NSLock()
    /// Closed by the stop: no pin or renewal is written after it.
    let leaseWriteGate = DNSWriteGate()

    // MARK: 0.4.6 (`TunnelGuardFix.swift`, `Fixes046.swift`)

    /// The tunnel guard's looks: pf and the route table read, rules loaded and flushed. A queue of
    /// its own, so that a run of the fixes does not hold up taking the block back.
    let tunnelGuardQueue = DispatchQueue(label: "dev.lumen.helper.tunnelguard")
    /// The watchdog's queue and timer: they flush the anchor when the core queue stops ticking.
    let watchdogQueue = DispatchQueue(label: "dev.lumen.helper.watchdog")
    let tunnelWatchdog = TunnelWatchdog()
    var watchdogTimer: DispatchSourceTimer?
    /// What `TunnelGuard.decide` keeps between looks, in memory only (`TunnelGuardMemory`).
    var tunnelGuardMemory = TunnelGuardMemory()
    var tunnelGuardRunning = false
    var tunnelGuardAgain = false
    /// One look was made since the start: rules a helper that died left in the anchor are taken
    /// back even with nothing on record.
    var tunnelGuardLooked = false
    /// What the guard waits for, for the status (`HelperStatus.tunnelGuard`).
    var tunnelGuardWait: TunnelGuardWait?
    var lastTunnelGuardLine: String?
    /// When the agent last submitted an exit it measured after it had the apply in hand
    /// (`TunnelGuard.submissionConfirms`): the guard's confirmation window counts it
    /// (`TunnelGuard.confirmation`). A heartbeat's "confirmed" never counts: it may be older.
    var tunnelExitConfirmedAt: Timestamp?
    /// Held while pf is written for the guard (its reference taken, its rules loaded), and by the
    /// stop's flush (as `dnsWriteLock`). Never held across a `core.sync`: the stop runs on the
    /// core queue and waits for this lock only so long.
    let tunnelWriteLock = NSLock()
    /// A reference `pfctl -E` returned that is not on record yet: given back by any restore or
    /// stop while pf lists it (`TunnelGuard.tokensToRelease`).
    let pendingTunnelToken = PendingTunnelToken()
    /// Earlier applies' references newer ones replaced on record, until each is given back (0.4.6,
    /// after the third review; round 4: all of them, `EarlierTunnelTokens`): the stop gives them
    /// back too.
    let earlierTunnelTokens = EarlierTunnelTokens()
    /// References a restore gave back that the record still holds: never released again
    /// (`ReleasedTunnelTokens`).
    let releasedTunnelTokens = ReleasedTunnelTokens()
    /// Closed by the stop: no rule of the guard is loaded after it.
    let tunnelWriteGate = DNSWriteGate()
    /// Held while an apply writes what the stop's take-back judges (Wi‑Fi power, a browser policy;
    /// round 8), from after its record's save through the write, and by the stop from before its
    /// take-back reads them until its end (as `dnsWriteLock`). Never held across a `core.sync`:
    /// the stop runs on the core queue and waits for this lock only so long
    /// (`StopTakeBack.lockWait`).
    let fixes046WriteLock = NSLock()
    /// Closed by the stop: no such write starts after it (`Helper.writeJudgedAtStop`).
    let fixes046WriteGate = DNSWriteGate()
    /// Wi-Fi off (`WiFiPower`): what it waits for, whether a wired network carries the Mac, and
    /// the failed applies in a row. In memory only.
    var wifiPowerWait: WiFiPowerWait?
    var wiredNetwork: Bool?
    var wifiPowerFailures = 0
    var wifiPowerRunning = false
    var wifiPowerAgain = false
    var lastWiFiPowerLine: String?
    /// The text last written to the undo list (`HelperExec046.undoText`; `.some(nil)`: removed).
    var lastUndoText: String??
    /// The generic name (`FixPlan.genericName`) as the last reading of the fixes gave it, for the undo
    /// list's SMB lines; `nil` until a reading.
    var undoGeneric: String?

    init(mode: Mode) {
        self.mode = mode
    }

    var now: Timestamp { Date().timeIntervalSince1970 }

    // MARK: Start

    /// Loads what the installer and the last run left, records the originals that are not on
    /// record yet, and (as a daemon) starts listening and watching. Called on `core`.
    func start() {
        dispatchPrecondition(condition: .onQueue(core))
        pin = RootFiles.text(HelperNames.pinFile).flatMap { CodesignParse.isCDHash($0) ? $0 : nil }
        let installed = RootFiles.text(HelperNames.ownerFile).flatMap { UInt32($0) }
        loadRecord()
        loadFixes()
        if let uid = installed, uid != 0 {
            if let recorded = record.ownerUID, recorded != uid {
                // Installed again by another user: the list was the other user's choice.
                thawAll(reason: "the owner changed")
                record.protectedApps = []
                log.write("the owner changed: the protected list was cleared")
            }
            record.ownerUID = uid
        }
        owner = record.ownerUID ?? 0
        ownerHome = Helper.home(of: owner)
        recordOriginals()
        saveRecord()
        log.write("start (\(mode == .daemon ? "daemon" : "admin")): pin \(pin == nil ? "missing" : "present"), owner \(owner == 0 ? "missing" : "present"), "
                  + "\(record.protectedApps.count) protected apps, \(record.frozen.count) processes left frozen, protection "
                  + (record.enabled ? "on" : "off"))
        guard mode == .daemon else { return }
        if let pin = pin, owner != 0 {
            server = XPCServer(helper: self, pin: pin, owner: owner)
        } else {
            log.write("not listening: no pin or no owner on record")
        }
        startUpdates()
        events = SystemEvents(helper: self)
        events?.start()
        startTimers()
        readListedZones()
        refreshFacts("start")
        reconcile("start")
        runSelfTest {}
    }

    /// The zone link as it was before the helper changed anything, and the Preboot copy's, unless
    /// on record already (record before write: a change is never made before its original is kept).
    func recordOriginals() {
        let text = RootFiles.linkText("/private/etc/localtime")
        if record.originals.zoneLink == nil {
            var info = Darwin.stat()
            if let text = text {
                record.originals.keep(\.zoneLink, text, at: now)
            } else if lstat("/private/etc/localtime", &info) != 0 && errno == ENOENT {
                // No link at all is an original too (the Mac in universal time); anything else
                // (a plain file) is not one the helper could put back, and stays unrecorded.
                record.originals.keep(\.zoneLink, nil, at: now)
            }
        }
        if record.prebootOriginal == nil, let path = Helper.prebootLinkPath(), let copy = RootFiles.linkText(path) {
            record.prebootOriginal = HelperOriginals.Entry(value: copy, at: now)
        }
        linkText = text
    }

    static func home(of uid: uid_t) -> String {
        guard uid != 0, let entry = getpwuid(uid), let directory = entry.pointee.pw_dir else { return "/var/empty" }
        let path = String(cString: directory)
        return path.hasPrefix("/") ? path : "/var/empty"
    }

    static func prebootLinkPath() -> String? {
        var size = 0
        guard sysctlbyname("kern.apfsprebootuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.apfsprebootuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        return SystemPrefsParse.prebootLink(uuid: String(cString: buffer))
    }

    // MARK: Persistence

    func loadRecord() {
        guard let data = RootFiles.read(HelperNames.recordFile) else { return }
        do {
            record = try HelperRecord.decode(data)
        } catch HelperRecordError.newerSchema {
            // A newer helper's record is neither read nor overwritten.
            log.write("the record was written by a newer helper: ending")
            exit(78)
        } catch {
            log.write("the record cannot be read: starting from an empty one, the old file kept aside")
            _ = rename(HelperNames.recordFile, HelperNames.recordFile + ".unreadable")
        }
    }

    /// Writes the record to disk; `false` (and a line in the log) when it could not be. A caller
    /// that is about to change a setting whose original it holds checks it: nothing is changed
    /// whose original is not on disk (`DNSFollow.stepsToWrite`).
    @discardableResult
    func saveRecord() -> Bool {
        guard let data = try? record.encoded(), RootFiles.write(data, to: HelperNames.recordFile) else {
            log.write("the record could not be saved")
            return false
        }
        // 0.4.6: the undo list next to the record, after every save (`Fixes046.swift`).
        writeUndoList()
        return true
    }

    /// The fixes' state; a helper that has none yet (a fresh install) starts from
    /// `HelperFixState.initial`: every fix of the helper's is wanted.
    func loadFixes() {
        guard let data = RootFiles.read(HelperNames.fixesFile), let state = try? JSONDecoder().decode(HelperFixState.self, from: data) else {
            var info = Darwin.stat()
            if lstat(HelperNames.fixesFile, &info) == 0 { log.write("the fixes' state cannot be read: starting from the first one") }
            fixState = .initial
            saveFixes()
            return
        }
        fixState = state
    }

    func saveFixes() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(fixState), RootFiles.write(data, to: HelperNames.fixesFile) else {
            log.write("the fixes' state could not be saved")
            return
        }
    }

    // MARK: Timers

    func startTimers() {
        timers.append(repeating(every: 1) { [weak self] in self?.tick() })
        timers.append(repeating(every: 10) { [weak self] in self?.refreshFacts("timer") })
        timers.append(repeating(every: 60) { [weak self] in self?.recheckFixes() })
        startTunnelWatchdog()
    }

    func repeating(every seconds: Double, _ action: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: core)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(50))
        timer.setEventHandler(handler: action)
        timer.resume()
        return timer
    }

    /// Every second: the link, the admin requests, the frozen processes, and a decision (ages grow
    /// without any event).
    func tick() {
        // The tunnel guard's watchdog sees the core queue tick (0.4.6).
        tunnelWatchdog.tick(armed: tunnelGuardMayStand)
        linkText = RootFiles.linkText("/private/etc/localtime")
        settleUpdate()
        resumeFollowingIfDue()
        if lock.frozen { recheckFrozen() }
        checkLocationFix()
        reconcile(nil)
        serveAdminRequests()
    }

    /// Following the exit stopped after too many changes: it resumes by itself once it has been
    /// stopped for long enough (`HelperPolicy.resumeIfDue`, 0.4.0).
    func resumeFollowingIfDue() {
        guard mode == .daemon else { return }
        switch HelperPolicy.resumeIfDue(record: &record, lastSubmission: &lastSubmission, lastVerdict: &lastVerdict, now: now) {
        case .nothing:
            break
        case .waiting(_, let restamped):
            if restamped { saveRecord() }
        case .resumed:
            saveRecord()
            log.write("following the exit resumed by itself")
        }
    }

    /// Location Services read on by the agent while their fix is chosen: that fix again, as often
    /// as `LocationRetry` allows.
    func retryLocationIfDue() {
        guard mode == .daemon, !updateProbation else { return }
        let due = locationRetry.due(wanted: fixState.isWanted(.locationServicesOff), status: fixState.status[.locationServicesOff],
                                    agentReading: report?.locationServicesEnabled, busy: fixesRunning, now: now)
        guard due else { return }
        log.write("Location Services read on while their fix is chosen: trying it again (\(locationRetry))")
        runFixes(reason: "Location Services read on again", scope: .location)
    }

    // MARK: The decision

    /// Decides again and carries the decision out: the confirmed pair into the record, the freeze
    /// or the thaw, the zone write. `why` names the event for the log (nil: the timer, not logged
    /// unless the decision changed).
    func reconcile(_ why: String?) {
        dispatchPrecondition(condition: .onQueue(core))
        // `admin` with no helper running decides nothing: it has no agent and no facts. It freezes
        // only for the restore, and lets go what it froze (or a helper that died left frozen).
        guard mode == .daemon else {
            if holdFrozen {
                freeze()
            } else if !record.frozen.isEmpty {
                thawAll(reason: "admin")
            }
            return
        }
        let mono = clock.now()
        // A link found holding the accepted zone counts as written: a change after this one is
        // somebody else's, for the zone guard.
        if writtenZone == nil, let accepted = record.acceptedZone, ZoneLinkText.holds(linkText, zone: accepted) {
            writtenZone = accepted
        }
        let outcome = HelperLoop.decide(loopInput(mono: mono))
        composedExit = outcome.exit
        if outcome.pair != record.confirmedPair {
            record.confirmedPair = outcome.pair
            saveRecord()
        }
        power = outcome.power
        lock = outcome.lock
        let text = outcome.description
        if text != lastDecisionText || why != nil {
            log.write((why.map { "\($0): " } ?? "") + text)
            lastDecisionText = text
        }
        if outcome.guardDecision == .alarm {
            // It waits ten minutes from its last rewrite, or less when the cause goes (Location
            // Services turned off: `ZoneGuard.causeGone`), a new zone is accepted or an
            // administrator acts; then it puts the zone back once more.
            if !guardAlarm {
                log.write("zone guard: something keeps changing the zone; it is not put back for ten minutes, or until the cause is gone")
            }
            guardAlarm = true
        } else {
            guardAlarm = false
        }

        if lock.frozen || holdFrozen {
            freeze()
        } else if !record.frozen.isEmpty {
            thawAll(reason: "the lock lifted")
        }
        updateWatcher()
        scheduleThawCheck()

        if let action = outcome.zoneAction, !transition {
            if let failed = writeFailedAt, mono - failed < 30 {
                // A write that failed is tried again after a pause, not in a loop.
            } else {
                startWrite(action)
            }
        }
    }

    /// Everything a decision goes by, as the helper knows it now. The environment reading counts
    /// only while it is recent.
    func loopInput(mono: Double) -> HelperLoopInput {
        var input = HelperLoopInput(record: record, previous: lock, report: report, reportAt: reportAt, nodeGuard: nodeGuard,
                                    lastSubmission: lastSubmission, lastVerdict: lastVerdict, environment: recentEnvironment(mono: mono),
                                    resolverOwnerIsClient: resolverOwnerIsClient, linkText: linkText,
                                    locationServicesFile: locationServicesFile, agentRegistered: pin != nil, power: power,
                                    transition: transition, session: session, lastChange: lastChange, writtenZone: writtenZone,
                                    now: now, mono: mono, dnsServers: readDNSServers, daemonVPN: daemonVPN)
        input.updateProbation = updateProbation
        return input
    }

    /// The environment reading, while it is recent enough to go by.
    func recentEnvironment(mono: Double) -> HelperEnvironment? {
        environment.flatMap { mono - $0.at <= HelperLoop.environmentMaxAge ? $0.value : nil }
    }

    /// The end of the thaw delay, to the moment.
    func scheduleThawCheck() {
        thawTimer?.cancel()
        thawTimer = nil
        guard let due = LockPolicy.nextCheck(lock, limits: LockLimits()) else { return }
        let timer = DispatchSource.makeTimerSource(queue: core)
        timer.schedule(deadline: .now() + max(0.01, due - now), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.reconcile(nil) }
        timer.resume()
        thawTimer = timer
    }

    // MARK: Status

    // MARK: The region following the exit (0.4.5, `DeviceRegionFix.swift`)

    /// What `DeviceRegion.decide` keeps between looks, in memory only: a start tries a load anew.
    var deviceRegionMemory = DeviceRegionMemory()
    /// A look is under way on the fixes queue; one asked for meanwhile follows it.
    var deviceRegionRunning = false
    var deviceRegionAgain = false
    /// The last line logged about the fix.
    var lastDeviceRegionLine: String?
    /// The kext's state for the status: only while the fix is wanted or something of it is on record.
    var regionKext: KextState?
    /// When an unload of the kext was last tried (a busy kext is not asked every ten seconds).
    var regionUnloadTriedAt: Timestamp?

    /// What the agent's window shows: never an original, the fingerprint or the owner. While the
    /// session is ending the lock is suspended and names no reason, and the status says so, so
    /// that no agent (one started again after a logout was cancelled included) takes the clear lock
    /// for a clear path and measures the exit (review: agent-gate-open-during-session-ending).
    /// The zone guard's alarm goes with it as the last decision left it (`guardAlarm`), so that the
    /// window can say that something keeps changing the zone (field review HELPER-SIP-3, LOCK-5).
    func status(forAgent: Bool = true) -> HelperStatus {
        var hidden: [CannotHide] = [.helperVisible]
        if writtenZone != nil || record.acceptedZone != nil { hidden.append(.linkChangeTime) }
        if preboot == .stale { hidden.append(.prebootStale) }
        if fixState.cityKeysReturned { hidden.append(.cityKeysReturned) }
        hidden = HelperFixes.cannotHide(hidden, locationFix: fixState.status[.locationServicesOff], agentReading: report?.locationServicesEnabled)
        if webContentNotFrozen { hidden.append(.webContentNotFrozen) }
        var full = HelperStatus(record: record, lock: lock, exit: composedExit, fixes: fixState.report, cannotHide: hidden,
                                selfTest: selfTest?.verdicts, sessionEnding: session.isEnding(at: clock.now()), zoneGuardAlarm: guardAlarm,
                                testTrust: testTrustInUse, regionKext: regionKext)
        // 0.4.6: what the tunnel guard and Wi-Fi off wait for, and whether a wired network is up
        // (a switch only); left out for an agent that cannot decode them (`FixVersions.status`).
        full.tunnelGuard = tunnelGuardWait
        full.wifiPower = wifiPowerWait
        full.wiredNetwork = wiredNetwork
        // The guard's apply that waits for the agent's measurement through it (0.4.6): the agent
        // measures at once when it sees a time it has not seen.
        full.tunnelGuardApplied = tunnelGuardMemory.appliedAt
        // 0.4.5: what an agent of 0.4.4 cannot decode (a fix it does not know, the router's
        // answer, the region kext) is left out for it; an administrator's status has all of it.
        return FixVersions.status(full, routerAnswers: routerAnswers, agentVersion: report?.version, forAgent: forAgent)
    }

    // MARK: Stop

    /// launchd's SIGTERM (bootout, a shutdown, KeepAlive's restart): every app the helper stopped
    /// goes on, the record is saved, and the helper ends. A helper switched off must not leave apps
    /// stopped. Nothing is restored here, that is `restore-all`, never a stop, with one exception:
    /// the system DNS fix's settings (0.4.4, `restoreDNSFollowOnStop`) go back at every stop, an
    /// update's included, and 0.4.6's tunnel guard is flushed (with what only 0.4.6 can undo,
    /// `takeBackOnStop046`). They point at a resolver only this helper watches: a helper that does
    /// not come back, or one from before the fix that an update rolled back to (it keeps their
    /// record and never puts it back), would leave the Mac's DNS on a client that may stop. The
    /// next start applies them again once the conditions have settled.
    ///
    /// Except while an update is under way (`HelperUpdate.thawsOnStop`): the job stops this helper
    /// so that the new one takes its place, and the new one carries on with the processes on
    /// record. Should none start, the job's last step (`admin thaw`) lets them go on. That is about
    /// the frozen processes alone (`thawsOnStop`); the DNS settings go back either way. The apps
    /// go on first: the DNS restore runs tools, and launchd waits for the end only so long.
    func stop() {
        dispatchPrecondition(condition: .onQueue(core))
        // The stop's clock (`StopTakeBack.budget`): monotonic, from the handling of SIGTERM.
        let stopStart = DispatchTime.now().uptimeNanoseconds
        // 0.4.6: the tunnel guard's gate closed and its anchor flushed before anything else
        // (after the third review): the restores below may take most of launchd's time.
        closeTunnelGuardAtStop()
        // Round 8: no Wi‑Fi or browser-policy write of an apply starts from here on; one under
        // way is waited for before the take-back reads (`takeBackOnStop046`).
        fixes046WriteGate.close()
        if mode == .daemon, !HelperUpdate.thawsOnStop(marker: Helper.readUpdateMarker(), now: now) {
            log.write("stopped while an update is under way: the frozen processes stay on record for the new helper")
        } else {
            thawAll(reason: "the helper stops")
        }
        // The kept lease (0.4.5) goes back to DHCP before the DNS fix puts its settings back: it
        // may hand the DNS fix's original back first. The router block stays: it cannot cut the
        // Mac off, and the next helper (or restore-all) takes it back by the record.
        restoreLeasePinOnStop()
        restoreDNSFollowOnStop()
        // 0.4.6: the tunnel guard's anchor is flushed at every stop; the changes only 0.4.6 can
        // undo go back unless the Mac shuts down or an update to 0.4.6 or later is under way
        // (`StopTakeBack`, `Fixes046.swift`).
        takeBackOnStop046(since: stopStart)
        saveRecord()
        saveFixes()
        log.write("stop")
        exit(0)
    }
}
