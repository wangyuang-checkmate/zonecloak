import Foundation

/// Which browser engine family an app belongs to. Only used for two decisions:
/// Chromium-family relaunches get `--restore-last-session`, and Firefox-family apps
/// are never auto-repaired when their environment cannot be read.
public enum AppFamily: Equatable, Sendable {
    case chromium
    case firefox
    case safari
    case other

    public static func of(_ bundleID: BundleID) -> AppFamily {
        let id = bundleID.lowercased()
        let chromium = ["com.google.chrome", "com.microsoft.edgemac", "org.chromium.chromium",
                        "com.brave.browser", "com.vivaldi.vivaldi"]
        if chromium.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return .chromium }
        if id.hasPrefix("org.mozilla.") { return .firefox }
        if id == "com.apple.safari" || id == "com.apple.safaritechnologypreview" { return .safari }
        return .other
    }
}

/// The engine: a pure function from (state, configuration, observed world, event) to
/// (new state, actions). It never touches a clock, a file or a process itself.
public enum Planner {

    /// Passed to Chromium-family apps when the tool reopens them, so their windows come back.
    public static let restoreSessionFlag = "--restore-last-session"

    /// Arguments the tool itself may add. A process whose only extra arguments are these still counts as an ordinary start.
    public static let toolArguments: Set<String> = [restoreSessionFlag, "--no-startup-window"]

    // MARK: Zones

    /// Whether two names are the same zone. Never compare zone names as strings: one zone has
    /// several names, and engines and services disagree on which they use.
    public static func same(_ a: ZoneID, _ b: ZoneID) -> Bool {
        ZoneCatalog.equivalent(a, b)
    }

    /// Apps shown (experiment S10) to pick up a change of the system zone while running: Chromium,
    /// Firefox, Safari and Apple's own apps. For anything else there is no evidence either way.
    public static func followsLive(_ bundleID: BundleID, _ config: Config) -> Bool {
        if config.liveFollow.contains(bundleID) { return true }
        if AppFamily.of(bundleID) != .other { return true }
        return bundleID.lowercased().hasPrefix("com.apple.")
    }

    /// The zone an app started without a zone of its own reads right now: the session variable
    /// while the session holds one, otherwise the system zone. This is a fact about the machine,
    /// not about the configured scope: the variable is in the session a moment before scope B is
    /// configured and a moment after it is left, and a start in between inherits it all the same.
    public static func carrierZone(_ config: Config, _ world: World) -> ZoneID {
        world.sessionZone ?? world.systemZone
    }

    public static func realZone(_ config: Config, _ world: World) -> ZoneID {
        if config.carrier == .system, let home = config.homeZone { return home }
        return world.systemZone
    }

    /// Whether a launch can give an app this zone: the carrier already does, or the name may be
    /// put into an environment. A rule that asks for anything else cannot be satisfied, and no
    /// app is quit or started on its account.
    static func canDeliver(_ zone: ZoneID, _ config: Config, _ world: World) -> Bool {
        same(zone, carrierZone(config, world)) || ZoneCatalog.isPassable(zone)
    }

    public static func activeZone(_ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        if config.carrier == .system { return world.systemZone }
        if config.syncEnabled, let z = state.syncedZone { return z }
        // Nothing was chosen yet: follow the system, whatever it is set to.
        return config.zoneChosen ? config.manualZone : world.systemZone
    }

    /// The zone a rule asks for, or `nil` when the app is not managed.
    public static func target(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID? {
        guard config.enabled, let rule = config.rules[bundleID] else { return nil }
        switch rule.mode {
        case .follow: return activeZone(state, config, world)
        case .fixed(let z): return z
        case .real:
            // In scope C the real zone is the recorded home zone. Without one it is not known,
            // and the system zone, which is the disguise there, must not stand in for it.
            if config.carrier == .system, config.homeZone == nil { return nil }
            return realZone(config, world)
        }
    }

    /// The zone an instance of this app should have right now, managed or not.
    public static func want(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        target(bundleID, state, config, world) ?? restingZone(config, world)
    }

    /// The zone an app without a rule is meant to run in: what a start without a zone of its own
    /// reads, except for a zone that is in the login session for a moment only (the self-check's).
    /// That one is nobody's wish: an app that runs in the system zone is not "stale" for those
    /// seconds, and one that the tool brings back is not to end up with it.
    static func restingZone(_ config: Config, _ world: World) -> ZoneID {
        world.sessionZoneIsTransient ? world.systemZone : carrierZone(config, world)
    }

    /// The session-variable zone in effect at time `t`, according to the epoch log.
    static func sessionZone(at t: Timestamp, _ state: EngineState) -> ZoneID? {
        var result: ZoneID?
        for entry in state.epochs.sorted(by: { $0.time < $1.time }) where entry.time <= t {
            switch entry.event {
            case .sessionSet(let z): result = z
            case .sessionUnset: result = nil
            case .systemZone: break
            }
        }
        return result
    }

    /// The system zone a process without an explicit TZ is taken to have.
    ///
    /// Outside scope C that is simply the current one. In scope C the system zone is the disguise,
    /// so nothing is assumed: apps shown to follow a change live get the current zone, all others
    /// keep the zone that was in effect when they started. Changes are recorded in every scope, so
    /// that the history is there when scope C is entered.
    static func systemZone(for p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        guard config.carrier == .system, !followsLive(p.bundleID, config) else { return world.systemZone }
        for entry in state.epochs.sorted(by: { $0.time < $1.time }) where entry.time > p.key.start {
            if case .systemZone(let from, _) = entry.event { return from }
        }
        return world.systemZone
    }

    static func ambient(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        sessionZone(at: p.key.start, state) ?? systemZone(for: p, state, config, world)
    }

    /// In scope C, a second zone a process may be running with: the current system zone, for a
    /// process without a zone of its own that was born under another one and has not been shown
    /// to follow a change. Whether it followed is not known, so it counts as being in a zone
    /// only when both candidates are that zone.
    static func otherCandidate(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID? {
        guard config.carrier == .system, !followsLive(p.bundleID, config) else { return nil }
        switch p.env {
        case .readable(let tz, _):
            if tz != nil { return nil }
        case .unreadable:
            if state.ledger[p.key]?.tz != nil || sessionZone(at: p.key.start, state) != nil { return nil }
        }
        let born = systemZone(for: p, state, config, world)
        return same(born, world.systemZone) ? nil : world.systemZone
    }

    /// Whether two launches carried different zones: by the zones, not by their names, and
    /// "no zone passed" equal only to itself.
    static func differ(_ a: ZoneID?, _ b: ZoneID?) -> Bool {
        switch (a, b) {
        case (nil, nil): return false
        case (let a?, let b?): return !same(a, b)
        default: return true
        }
    }

    /// Whether this process can be relied on to run with `zone`.
    static func runs(_ p: Proc, with zone: ZoneID, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        // A process that two launches with different zones ended in, and that does not show
        // which it was started with: its zone is not known, so it is relied on for none. It is
        // not what a plain start reads either, which is what an unknown process is taken for.
        if state.contested.contains(p.key), p.env == .unreadable { return false }
        guard same(actual(p, state, config, world), zone) else { return false }
        return otherCandidate(p, state, config, world).map { same($0, zone) } ?? true
    }

    /// The zone this process is taken to be running with. A readable environment is the primary
    /// evidence; the ledger and then the ambient rule are fallbacks for when it cannot be read.
    public static func actual(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        switch p.env {
        case .readable(let tz, _):
            return tz ?? systemZone(for: p, state, config, world)
        case .unreadable:
            return state.ledger[p.key]?.tz ?? ambient(p, state, config, world)
        }
    }

    // MARK: Classification

    /// An ordinary LaunchServices start: the parent is launchd and argv carries nothing the tool would not add itself.
    public static func isOrdinaryStart(_ p: Proc) -> Bool {
        guard p.parentIsLaunchd == true, let extra = p.extraArgs else { return false }
        return extra.allSatisfy { toolArguments.contains($0) || $0.hasPrefix("-psn_") }
    }

    /// An instance somebody else started in a way the tool cannot reproduce: not in the ledger and not
    /// an ordinary LaunchServices start (a test driver's child, a start with its own arguments).
    /// Unlike the `external` label, this does not depend on how many instances are running, so it
    /// stays true for such an instance while the tool's own instance is being restarted next to it.
    public static func isForeign(_ p: Proc, _ state: EngineState) -> Bool {
        state.ledger[p.key] == nil && !isOrdinaryStart(p)
    }

    /// A foreign instance next to at least one other instance: labelled, never quit. A foreign
    /// instance that is the only one can still be restarted by the user. Independent of rules and
    /// verification results, so that it is safe to use when choosing what to quit.
    static func isExternal(_ p: Proc, _ state: EngineState, _ world: World) -> Bool {
        isForeign(p, state) && instances(of: p.bundleID, world).count > 1
    }

    /// How the zone reached (or failed to reach) this particular process.
    static func injection(of p: Proc, _ state: EngineState, _ config: Config) -> Injection {
        let sessionAtBirth = sessionZone(at: p.key.start, state)
        switch p.env {
        case .readable(let tz, _):
            if let tz = tz { return sessionAtBirth.map { same(tz, $0) } ?? false ? .sessionVar : .explicitEnv }
        case .unreadable:
            if state.ledger[p.key]?.tz != nil { return .explicitEnv }
            if sessionAtBirth != nil { return .sessionVar }
        }
        return config.carrier == .system ? .systemZone : .none
    }

    /// How the wanted zone would reach a freshly started instance of this app.
    static func plannedInjection(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Injection {
        if passesZone(want(bundleID, state, config, world), config, world) { return .explicitEnv }
        if world.sessionZone != nil { return .sessionVar }
        return config.carrier == .system ? .systemZone : .none
    }

    /// Whether a launch by the tool puts the zone into the app's environment. It does not when
    /// the carrier already gives the app that zone, with one exception: a variable in the login
    /// session that is not the configured carrier. Such a variable is there for a moment only
    /// (the self-check sets one for a few seconds; one left by a run that died is taken back at
    /// the next start), and an app started bare in that moment may or may not have read it.
    static func passesZone(_ wanted: ZoneID, _ config: Config, _ world: World) -> Bool {
        if !same(wanted, carrierZone(config, world)) { return true }
        return world.sessionZoneIsTransient || (world.sessionZone != nil && config.carrier != .session)
    }

    /// Whether what can be read of a process agrees with a launch that passed `tz` (or nothing).
    /// Where the environment cannot be read there is nothing to disagree with.
    static func showsZone(_ p: Proc, _ tz: ZoneID?) -> Bool {
        guard case .readable(let seen, _) = p.env else { return true }
        if let passed = tz { return seen.map { same($0, passed) } ?? false }
        return seen == nil
    }

    /// An ordinary start as far as can be told: launchd's child, with no arguments of somebody
    /// else's. A process that has only just started has no arguments to read yet; that is no
    /// reason to take it for somebody else's.
    static func mayBeOrdinaryStart(_ p: Proc) -> Bool {
        guard p.parentIsLaunchd == true else { return false }
        return p.extraArgs == nil || isOrdinaryStart(p)
    }

    /// The process a hand-over made, if one of the running instances is it: not yet the tool's
    /// by its ledger, started from the hand-over on and within the time a late completion is
    /// honoured for, an ordinary start, and showing the zone the hand-over passed where that
    /// can be read. The earliest such instance.
    static func product(of handed: HandOver, _ b: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Proc? {
        instances(of: b, world)
            .filter { state.ledger[$0.key] == nil && $0.key.start >= handed.since - 1
                && $0.key.start < handed.since + config.timing.intentExpiry && isOrdinaryStart($0) && showsZone($0, handed.tz) }
            .min { $0.key.start < $1.key.start }
    }

    static func verifyResult(_ bundleID: BundleID, _ injection: Injection, _ state: EngineState, _ world: World) -> VerifyResult? {
        guard injection != .none else { return nil }
        let key = VerifyKey(bundleID: bundleID, appVersion: world.appVersions[bundleID] ?? "",
                            osBuild: world.osBuild, injection: injection)
        return state.verify[key]
    }

    static func instances(of bundleID: BundleID, _ world: World) -> [Proc] {
        world.procs.filter { $0.bundleID == bundleID }
    }

    public static func classify(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ProcStatus {
        let b = p.bundleID
        guard let t = target(b, state, config, world) else {
            if runs(p, with: restingZone(config, world), state, config, world) { return .unmanaged }
            // Somebody else's instance next to others is nothing the tool restarts, rule or no rule.
            return isExternal(p, state, world) ? .external : .stale
        }
        let own = injection(of: p, state, config)
        if runs(p, with: t, state, config, world) {
            if verifyResult(b, own, state, world) == .fail { return .ineffective }
            return .active(evidence(p, target: t, injection: own, state, world))
        }
        if verifyResult(b, plannedInjection(b, state, config, world), state, world) == .fail { return .ineffective }
        // A zone no launch can deliver: a restart would bring the app back exactly as it is.
        if !canDeliver(t, config, world) { return .ineffective }
        if isExternal(p, state, world) { return .external }
        return .needsRelaunch
    }

    static func evidence(_ p: Proc, target t: ZoneID, injection: Injection, _ state: EngineState, _ world: World) -> Evidence {
        // TZFILE outranks TZ for part of the system and may point anywhere: nothing is known for sure.
        if case .readable(_, true) = p.env { return .presumed }
        if injection == .none {
            // "Nothing had to be passed" is known from a readable environment or from the tool's
            // own record of the start. For anything else it is an assumption.
            if p.env == .unreadable, state.ledger[p.key] == nil { return .presumed }
            return .native
        }
        if verifyResult(p.bundleID, injection, state, world) == .pass { return .verified }
        switch p.env {
        case .readable(let tz, _):
            if let tz = tz, same(tz, t) { return .injected }
        case .unreadable:
            if let tz = state.ledger[p.key]?.tz, same(tz, t) { return .injected }
        }
        return .presumed
    }

    /// Whether an instance the tool is responsible for runs with a zone other than the wanted one.
    /// Nothing is ever handed to such an instance.
    public static func hasWrongZoneInstance(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        let wanted = want(bundleID, state, config, world)
        return instances(of: bundleID, world).contains { !isForeign($0, state) && !runs($0, with: wanted, state, config, world) }
    }

    /// A reopen whose completion is overdue. The promise is kept on disk in case the tool dies,
    /// but it no longer holds anything back: the user starting or restarting the app replaces it.
    static func hasOverdueReopen(_ bundleID: BundleID, _ state: EngineState) -> Bool {
        guard case .launching? = state.intents[bundleID]?.phase else { return false }
        return state.pendingLaunches[bundleID] == nil
    }

    /// Whether the tool is in the middle of quitting or starting this app, or waiting for it to quit.
    public static func isBusy(_ bundleID: BundleID, _ state: EngineState) -> Bool {
        if operationInProgress(bundleID, state) { return true }
        if case .waitingQuit? = state.intents[bundleID]?.phase { return true }
        return false
    }

    /// Whether any restart is in flight. The tool does not exit while this is true, unless the session is ending.
    public static func inFlight(_ state: EngineState) -> Bool {
        !state.pendingLaunches.isEmpty || state.intents.keys.contains { operationInProgress($0, state) }
    }

    // MARK: Automatic repair gating

    static func proofKey(_ bundleID: BundleID, _ world: World) -> String { "\(bundleID)|\(world.osBuild)" }

    /// Whether automatic repair may act on this process at all (rule, pause, local proof, verification).
    static func autoAllowed(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        let b = p.bundleID
        guard config.rules[b]?.enforce == .auto else { return false }
        if state.guardState.paused.contains(b) { return false }
        let key = proofKey(b, world)
        if state.autoDemoted.contains(key) { return false }
        if world.autoNeedsLocalProof && !state.autoProven.contains(key) { return false }
        // A Firefox that restarts itself keeps its environment; when the environment cannot be
        // read, that case cannot be told apart from a cold start, so only prompt.
        if AppFamily.of(b) == .firefox, p.env == .unreadable { return false }
        if verifyResult(b, plannedInjection(b, state, config, world), state, world) == .fail { return false }
        return true
    }

    static func isSuspended(_ state: EngineState, _ world: World) -> Bool {
        if let until = state.suspendedUntil { return world.now < until }
        return false
    }

    static func operationInProgress(_ bundleID: BundleID, _ state: EngineState) -> Bool {
        if state.pendingLaunches[bundleID] != nil { return true }
        if let intent = state.intents[bundleID] {
            switch intent.phase {
            case .terminating, .reopening: return true
            // A launch that has outlived its timeout no longer blocks anything.
            case .launching, .waitingQuit, .awaitingUser: return false
            }
        }
        return false
    }

    // MARK: Step

    /// Advances the engine by one event. Returns the actions the platform layer must carry out, in order.
    /// When persisted state changed, `.persist` is always the first action, so an intent is on disk before any quit is sent.
    public static func step(_ state: inout EngineState, config: Config, world: World, event: Event) -> [Action] {
        let before = Persisted(state)
        var actions: [Action] = []

        // "Shut down cleanly" is only true from the power-off to the exit. Anything that happens
        // afterwards means the tool is still at work, and a death from here on is a crash again.
        if case .powerOff = event {} else { state.cleanShutdown = false }
        // A change of the system zone is recorded before anything is judged against the new zone,
        // and within the step that notices it: a step of its own ahead of `.toolStarted` would
        // act on a state the start then resets. The zone last seen is saved, so a change made
        // while the tool was not running is noticed at its next start in the same way.
        if let last = state.lastSystemZone, last != world.systemZone {
            if case .carrierChanged(.systemZone) = event {
                // Whoever sent the event records it below.
            } else {
                recordEpoch(.systemZone(from: last, to: world.systemZone), &state, world)
            }
        }
        state.lastSystemZone = world.systemZone
        expireLaunches(&state, config, world, &actions)
        endSuspension(&state, config, world)

        handle(event, &state, config, world, &actions)
        advanceIntents(&state, config, world, &actions)
        observe(&state, config, world, &actions)
        keepWarm(&state, config, world, &actions)
        scheduleWake(state, config, world, &actions)

        if Persisted(state) != before { actions.insert(.persist, at: 0) }
        return actions
    }

    private static func handle(_ event: Event, _ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        switch event {
        case .toolStarted(let afterCrash):
            state.cleanShutdown = false
            state.firstEnumerationPending = true
            state.seen = []
            state.pendingLaunches = [:]
            state.lateLaunches = [:]
            state.lapsedLaunches = [:]
            state.settled = []
            state.suspendedUntil = nil
            state.draining = false
            state.handedOver = [:]
            let alive = Set(world.procs.map(\.key))
            // What is not known about a process stays not known for as long as it runs.
            state.contested = state.contested.filter { alive.contains($0) }
            state.ledger = state.ledger.filter { alive.contains($0.key) }
            // The session variable does not outlive the login session it was written into: what
            // the log says about an earlier login is not true of this one. When the start of this
            // login is not known and the session holds no variable now, nothing is assumed either.
            if let login = world.loginTime {
                state.epochs.removeAll { $0.isSessionEvent && $0.time < login }
            } else if world.sessionZone == nil {
                state.epochs.removeAll { $0.isSessionEvent }
            }
            for b in state.intents.keys.sorted() {
                guard var intent = state.intents[b] else { continue }
                // A reopen that was already handed to the system: if its product is running, it is
                // ours, whatever happened to the tool in between. Only an ordinary start can be
                // that product; an instance somebody started in their own way never is.
                if case .launching(let since, let tz) = intent.phase {
                    // That product started in the login session the launch was made in, and
                    // within the time a late completion is honoured for. What started in a later
                    // login, or long after the hand-over, is somebody's own start. (The bound is
                    // on the start of the process, not on how long the tool was away: the true
                    // product is still recognised when the tool comes back a day later.)
                    let sameLogin = world.loginTime.map { $0 <= since } ?? true
                    // (Where the environment can be read it has to show what the reopen passed;
                    // otherwise this is a start by somebody else in the meantime.)
                    let handed = HandOver(since: since, tz: tz)
                    let product = !sameLogin ? nil : product(of: handed, b, state, config, world)
                    if let product = product {
                        state.ledger[product.key] = LedgerEntry(tz: tz, args: intent.args, launchedAt: since)
                        state.intents[b] = nil
                        continue
                    }
                    if instances(of: b, world).contains(where: { !isForeign($0, state) }) {
                        state.intents[b] = nil
                        continue
                    }
                    // Nothing came of it, as far as can be seen: treat it like a promise whose
                    // victims are gone. The system may still go through with that launch, or have
                    // done so already without the process list showing it yet; if the reopen is
                    // repeated, a process from that time on is its product.
                    intent.victims = []
                    if sameLogin { state.handedOver[b] = handed }
                }
                guard afterCrash else { state.intents[b] = nil; continue }
                // Nobody is waiting for these addresses any more, and a restart picked up after
                // the tool died is no proof of a clean one.
                intent.urls = []
                intent.wentWaiting = true
                let victimsAlive = intent.victims.contains { alive.contains($0) }
                let age = world.now - intent.createdAt
                if victimsAlive {
                    // The app never quit: nothing was lost, the promise simply continues.
                    if age >= config.timing.intentExpiry { state.intents[b] = nil; continue }
                    intent.phase = .waitingQuit
                } else if age <= config.timing.crashIntentGrace {
                    intent.phase = .reopening(at: world.now)
                } else if instances(of: b, world).contains(where: { !isForeign($0, state) }) {
                    // The app is running again: nothing is owed, so there is nothing to ask.
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.alreadyRunning))))
                    continue
                } else {
                    intent.phase = .awaitingUser
                    intent.createdAt = world.now        // the question expires from now
                    actions.append(.askAboutIntent(b))
                }
                state.intents[b] = intent
            }
            // Keep-warm apps that are not running get the same check as after a quit.
            for (b, rule) in config.rules where rule.keepWarm && instances(of: b, world).isEmpty {
                state.warmDue[b] = world.now
            }
            state.runningBundles = Set(world.procs.map(\.bundleID))

        case .procsChanged, .tick, .configChanged:
            break

        case .carrierChanged(let epoch):
            // Recorded in every scope: it is a fact about the past that scope C needs later.
            recordEpoch(epoch, &state, world)

        case .syncCommitted(let zone):
            state.syncedZone = zone

        case .launchCompleted(let b, let opID, let outcome):
            let pending: PendingLaunch
            var overtaken = false
            if let live = state.pendingLaunches[b], live.opID == opID {
                pending = live
                state.pendingLaunches[b] = nil
            } else if let late = state.lateLaunches[opID], late.bundleID == b {
                pending = late.pending
                state.lateLaunches[opID] = nil
                // An overdue launch was reported as stalled, and nobody waits for it. When a
                // newer launch of the app is with the system, what becomes of the old one is
                // recorded but not reported: the report would be taken for the answer to the
                // newer request, which is answered by its own completion.
                overtaken = state.pendingLaunches[b] != nil
            } else {
                // A launch that was given up long ago has completed after all. It is not
                // honoured: nothing is recorded and nothing is reported. But the process it
                // names may be its work, and then no other launch that carried another zone
                // may claim that process, before this or after.
                if let lapsed = state.lapsedLaunches[opID], lapsed.bundleID == b {
                    state.lapsedLaunches[opID] = nil
                    if let key = outcome.key, lapsed.pending.couldHaveMade(key), !state.settled.contains(key) {
                        var others = state.lateLaunches.values.filter { $0.bundleID == b }.map(\.pending)
                        if let live = state.pendingLaunches[b] { others.append(live) }
                        let claimed = state.ledger[key].map { differ($0.tz, lapsed.pending.tz) } ?? false
                        if claimed || others.contains(where: { differ($0.tz, lapsed.pending.tz) && $0.couldHaveMade(key) }) {
                            state.contested.insert(key)
                            state.ledger[key] = nil
                            actions.append(.log("a launch of \(b) that was given up and a later one ended in one process; the zone it was started with is not known"))
                        }
                    }
                }
                break
            }
            // Whether this is the completion of the reopen in flight is said by the launch it is
            // for, not by the phase alone: an older, overdue launch of the same app can complete
            // while a reopen is under way.
            let reopening: Bool
            if case .launching(let since, _)? = state.intents[b]?.phase, pending.source != nil, pending.openedAt == since {
                reopening = true
            } else {
                reopening = false
            }
            var isNew = outcome.key.map { pending.couldHaveMade($0) } ?? false
            // A process that is known to be the work of a launch with another zone (the system
            // made it for a launch that asked for a new instance, or it shows the zone that
            // launch passed) is not this launch's: this open was handed to it.
            if let key = outcome.key, state.settled.contains(key), let entry = state.ledger[key], differ(entry.tz, pending.tz) {
                isNew = false
            }
            // The zone the process was started with, if it is this launch's work or that of the
            // hand-over this launch stands in for.
            var madeWith = pending.tz
            if isNew, let key = outcome.key, let handed = pending.handOver {
                if key.start < pending.openedAt {
                    // It started before this launch was issued, so this launch did not make it.
                    // It can be what the earlier hand-over made, if it looks like that: an
                    // ordinary start that shows, where it can be read, the zone that was passed
                    // then, and that began soon after the hand-over (within the time the tool
                    // itself waits for a launch). Its zone is that one. Later than that it is
                    // more likely somebody's own start, which cannot be told from a hand-over
                    // that went through late: where it does not show its zone, nothing is
                    // claimed about it and it is not repaired on a guess. Anything else is an
                    // instance that was there.
                    let landed = world.procs.first { $0.key == key }
                    let fits = landed.map { mayBeOrdinaryStart($0) && showsZone($0, handed.tz) } ?? false
                    if fits, key.start < handed.since + config.timing.launchTimeout {
                        madeWith = handed.tz
                    } else {
                        isNew = false
                        // The same where the process list does not show it yet: what it is
                        // cannot be judged, and it must not be taken for a cold start by the
                        // user and quit when it turns up.
                        if landed == nil || (fits && landed?.env == .unreadable) { state.contested.insert(key) }
                    }
                } else if differ(handed.tz, pending.tz), !pending.newInstance {
                    // (A launch that asked for a new instance is not handed to a process another
                    // launch made: what it names is its own work.)
                    // Either of the two can have made it, and they carried different zones. Where
                    // the process shows what it was started with, that decides: this launch's
                    // zone, or the earlier one's on an ordinary start. Where it shows neither, or
                    // nothing can be read, nothing is claimed.
                    let landed = world.procs.first { $0.key == key }
                    if let landed = landed, case .readable = landed.env, showsZone(landed, pending.tz) {
                        // This launch's own work.
                    } else if let landed = landed, case .readable = landed.env, mayBeOrdinaryStart(landed), showsZone(landed, handed.tz) {
                        madeWith = handed.tz
                    } else {
                        state.contested.insert(key)
                    }
                }
            }
            if isNew, let key = outcome.key {
                // Another launch of this app that carried another zone may have made this
                // process: it has claimed it already, or it is still outstanding and the process
                // fits it too (the system starts an app once and hands a second open to that
                // instance). Which of them it was is not known, so the process is treated like
                // an instance that was there before: nothing is recorded about its zone.
                var rivals = state.lateLaunches.values.filter { $0.bundleID == b }.map(\.pending)
                if let live = state.pendingLaunches[b] { rivals.append(live) }
                // None of that stands against a process that shows the zone it was started
                // with, or against a launch that asked for a new instance: the system made
                // that one for it.
                var settled = pending.newInstance
                if let landed = world.procs.first(where: { $0.key == key }), case .readable = landed.env, showsZone(landed, madeWith) {
                    settled = true
                }
                // A launch that was given up casts its doubt once: it makes one process at most.
                let doubting = settled ? [:] : state.lapsedLaunches.filter {
                    $0.value.bundleID == b && differ($0.value.pending.tz, madeWith) && $0.value.pending.couldHaveMade(key)
                }
                for opID in doubting.keys { state.lapsedLaunches[opID] = nil }
                let disputed = !settled && (state.contested.contains(key) || !doubting.isEmpty
                    || (state.ledger[key].map { differ($0.tz, madeWith) } ?? false)
                    || rivals.contains { differ($0.tz, madeWith) && $0.couldHaveMade(key) })
                if settled {
                    // Whatever another launch's completion said of this process before, or says later.
                    state.contested.remove(key)
                    state.settled.insert(key)
                }
                if disputed {
                    state.contested.insert(key)
                    state.ledger[key] = nil
                    actions.append(.log("two launches of \(b) ended in one process; the zone it was started with is not known"))
                    isNew = false
                }
            }
            if let key = outcome.key, isNew {
                state.ledger[key] = LedgerEntry(tz: madeWith, args: pending.args, launchedAt: world.now, warm: pending.warm)
                if pending.warm { state.lastWarmLaunch[b] = world.now }
                if pending.source == .manual && pending.clean {
                    // One clean, user-triggered restart on this OS build: automatic repair may be used from now on.
                    let proof = proofKey(b, world)
                    state.autoProven.insert(proof)
                    state.autoDemoted.remove(proof)
                }
                if reopening { state.intents[b] = nil }
                if !overtaken { actions.append(.report(AppReport(b, .launched))) }
            } else if let key = outcome.key {
                // The open landed on an instance that already existed: nothing is recorded, and
                // that instance is evaluated below as a process the tool did not start.
                if reopening { state.intents[b] = nil }
                // Which instance takes an open is the system's choice. When it chose one that runs
                // in another zone (somebody else's next to the tool's own, or a cold start the
                // process list did not show yet), say so. An instance the list still does not
                // show was not started by the tool: it reads whatever a plain start reads.
                let wanted = want(b, state, config, world)
                let landed = world.procs.first { $0.key == key }
                let right = landed.map { runs($0, with: wanted, state, config, world) } ?? same(wanted, carrierZone(config, world))
                if !overtaken { actions.append(.report(AppReport(b, right ? .delivered : .misdelivered))) }
            } else {
                let reason = outcome.error ?? "no application was returned"
                actions.append(.log("launch of \(b) failed: \(reason)"))
                if !overtaken { actions.append(.report(AppReport(b, .launchFailed(reason)))) }
                // A failure reported for a launch is not always the last word: the app has been
                // seen to appear all the same (measured once). So the launch is remembered as a
                // hand-over. An instance that fits it may be its work, or a start by the user in
                // the same moment: nothing is claimed about it, and it is not repaired on a guess.
                let handed = HandOver(since: pending.openedAt, tz: pending.tz)
                if reopening, instances(of: b, world).contains(where: { !isForeign($0, state) }) {
                    // The app is there, by this launch after all or by other means: it is not
                    // closed, so there is nothing to ask.
                    if let made = product(of: handed, b, state, config, world) { state.contested.insert(made.key) }
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.alreadyRunning))))
                } else if reopening, var intent = state.intents[b] {
                    // The tool quit this app and could not bring it back: say so instead of leaving it closed silently.
                    intent.phase = .awaitingUser
                    intent.createdAt = world.now
                    intent.wentWaiting = true
                    state.intents[b] = intent
                    state.handedOver[b] = handed
                    actions.append(.askAboutIntent(b))
                }
            }

        case .terminateRefused(let key):
            if let p = world.procs.first(where: { $0.key == key }) {
                // The system answers a repeated request with "not sent" when the app is already on
                // its way out (measured). That is no refusal: only the answer to the first
                // request says whether the app could be asked at all.
                if (state.quitAsks[p.bundleID] ?? 1) > 1 { break }
                demote(p.bundleID, &state, world)
                // Whatever becomes of this restart, it was not a clean one.
                if var intent = state.intents[p.bundleID], intent.victims.contains(key) {
                    intent.wentWaiting = true
                    state.intents[p.bundleID] = intent
                }
            }

        case .terminateNotSent(let key):
            // The promise could not be put on disk, so the app was not asked to quit. Nothing was
            // quit and nothing is owed: the restart ends here, and whoever asked for it hears why.
            // That is true of the first request only. When a repeat is held back, the app has
            // been asked already (with the promise on disk, or that request would not have gone
            // out): it may quit any moment, and the promise to reopen it stands.
            for b in state.intents.keys.sorted() {
                guard let intent = state.intents[b], intent.victims.contains(key) else { continue }
                guard case .terminating = intent.phase else { continue }
                if (state.quitAsks[b] ?? 1) > 1 { continue }
                state.intents[b] = nil
                actions.append(.report(AppReport(b, .abandoned(.notSaved))))
            }

        case .userRelaunch(let b, let urls):
            state.suspendedUntil = nil      // somebody is at the keyboard: no logout is in progress
            if var intent = state.intents[b], intent.phase == .awaitingUser {
                // The restart button is the answer to "this app was quit before the tool died; reopen it?".
                intent.phase = .reopening(at: world.now)
                intent.wentWaiting = true
                intent.urls = urls
                state.intents[b] = intent
                break
            }
            if hasOverdueReopen(b, state) { state.intents[b] = nil }
            if operationInProgress(b, state) || state.intents[b] != nil {
                actions.append(.report(AppReport(b, .launchIgnored(.busy))))
                break
            }
            if !startRelaunch(b, source: .manual, urls: urls, &state, config, world, &actions) {
                actions.append(.report(AppReport(b, .nothingToRestart)))
            }

        case .userCancelRelaunch(let b):
            if let intent = state.intents[b] {
                switch intent.phase {
                case .waitingQuit, .awaitingUser:
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.cancelled))))
                case .terminating, .reopening, .launching: break
                }
            }

        case .userLaunch(let b, let path, let urls, let args):
            // A start by the user ends any keep-warm pause.
            state.guardState.warmPaused.remove(b)
            state.guardState.warmQuickQuits[b] = nil
            state.warmDue[b] = nil
            state.warmChecking.remove(b)
            state.suspendedUntil = nil
            if case .awaitingUser? = state.intents[b]?.phase {
                // Starting the app is an answer to the question too.
                state.intents[b] = nil
            }
            // A start that takes the place of a reopen the tool still owes, with no instance of
            // the tool's or the user's running, brings back what the tool quit: it is issued
            // the way the reopen is (the session flag, a new instance next to somebody else's).
            let standsInForReopen = hasOverdueReopen(b, state) && !instances(of: b, world).contains { !isForeign($0, state) }
            if hasOverdueReopen(b, state) { state.intents[b] = nil }
            guard !operationInProgress(b, state), state.intents[b] == nil else {
                actions.append(.report(AppReport(b, .launchIgnored(.busy))))
                break
            }
            if hasWrongZoneInstance(b, state, config, world) {
                // Never deliver a URL to an instance running in the wrong zone.
                actions.append(.log("not launching \(b): an instance is running in the wrong zone"))
                actions.append(.report(AppReport(b, .launchIgnored(.wrongZone))))
                break
            }
            issueLaunch(b, path: path, urls: urls, args: args, hidden: false, warm: false, source: nil, clean: false,
                        isRelaunch: standsInForReopen, &state, config, world, &actions)

        case .userResume(let b):
            state.guardState.paused.remove(b)
            state.guardState.autoStarts[b] = nil

        case .userPauseWarm(let b):
            state.guardState.warmPaused.insert(b)
            state.warmDue[b] = nil
            state.warmChecking.remove(b)

        case .powerOff:
            for b in state.intents.keys.sorted() {
                // A reopen that is with the system cannot be taken back, so nothing is given up:
                // its completion says what became of it (and the ledger still gets its product).
                // That holds for an overdue one too; it has been reported as stalled already.
                if case .launching? = state.intents[b]?.phase { continue }
                actions.append(.report(AppReport(b, .abandoned(.powerOff))))
            }
            state.intents = [:]
            state.warmDue = [:]
            state.warmChecking = []
            state.suspendedUntil = world.now + config.timing.powerOffResume
            state.cleanShutdown = true

        case .verification(let key, let result):
            state.verify[key] = result

        case .exitChecked(let b, let confirmed):
            guard state.warmChecking.contains(b) else { break }
            state.warmChecking.remove(b)
            guard confirmed, warmEligible(b, state, config, world), instances(of: b, world).isEmpty else { break }
            guard let path = warmBundlePath(b, world, state) else { break }
            var starts = (state.guardState.warmStarts[b] ?? []).filter { world.now - $0 < config.timing.guardWindow }
            if starts.count >= config.timing.guardLimit - 1 {
                state.guardState.warmPaused.insert(b)
                state.guardState.warmStarts[b] = starts
                break
            }
            starts.append(world.now)
            state.guardState.warmStarts[b] = starts
            issueLaunch(b, path: path, urls: [], args: [], hidden: true, warm: true, source: nil, clean: false,
                        isRelaunch: false, &state, config, world, &actions)

        case .userResolveIntent(let b, let reopen):
            guard var intent = state.intents[b], intent.phase == .awaitingUser else { break }
            state.suspendedUntil = nil
            if reopen {
                intent.phase = .reopening(at: world.now)
                intent.wentWaiting = true
                state.intents[b] = intent
            } else {
                state.intents[b] = nil
                actions.append(.report(AppReport(b, .abandoned(.cancelled))))
            }

        case .beginShutdown:
            state.draining = true
            state.warmDue = [:]
            state.warmChecking = []
        }
    }

    /// How long a launch that was given up still counts as a possible maker of a process.
    static let lapsedLaunchMemory: Double = 86_400
    /// How long a reopen that is due is held back at most (see `reopenIsHeld`).
    static let reopenHoldLimit: Double = 10

    private static func recordEpoch(_ event: EpochEvent, _ state: inout EngineState, _ world: World) {
        state.epochs.append(EpochEntry(time: world.now, event: event))
        if state.epochs.count > 64 { state.epochs.removeFirst(state.epochs.count - 64) }
    }

    /// A launch whose completion is overdue stops blocking its app. It is remembered, so that a
    /// completion which does arrive later (somebody answered the system's dialog) is still honoured.
    private static func expireLaunches(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        for b in state.pendingLaunches.keys.sorted() {
            guard let pending = state.pendingLaunches[b], world.now >= pending.openedAt + config.timing.launchTimeout else { continue }
            state.pendingLaunches[b] = nil
            state.lateLaunches[pending.opID] = LateLaunch(bundleID: b, pending: pending)
            actions.append(.log("launch of \(b) has not completed after \(Int(config.timing.launchTimeout)) s"))
            actions.append(.report(AppReport(b, .launchStalled)))
        }
        // Given up for good after the time a late completion is honoured for. What is given up
        // is remembered until its completion arrives (see `lapsedLaunches`); a handful at most,
        // and never more than the newest of them.
        for (opID, late) in state.lateLaunches where world.now >= late.pending.openedAt + config.timing.intentExpiry {
            state.lateLaunches[opID] = nil
            state.lapsedLaunches[opID] = late
        }
        if state.lapsedLaunches.count > 32 {
            for opID in state.lapsedLaunches.keys.sorted().dropLast(32) { state.lapsedLaunches[opID] = nil }
        }
        // And not for ever: a day after it was issued a launch is taken to have come to nothing.
        state.lapsedLaunches = state.lapsedLaunches.filter { world.now < $0.value.pending.openedAt + lapsedLaunchMemory }
    }

    /// The logout that a power-off notification announced did not happen: the session is still
    /// here, so keep-warm apps that are not running are looked at again.
    private static func endSuspension(_ state: inout EngineState, _ config: Config, _ world: World) {
        guard let until = state.suspendedUntil, world.now >= until else { return }
        state.suspendedUntil = nil
        for (b, rule) in config.rules where rule.keepWarm && instances(of: b, world).isEmpty && state.warmDue[b] == nil {
            state.warmDue[b] = world.now
        }
    }

    private static func warmBundlePath(_ b: BundleID, _ world: World, _ state: EngineState) -> String? {
        world.appPaths[b]
    }

    private static func demote(_ b: BundleID, _ state: inout EngineState, _ world: World) {
        let proof = proofKey(b, world)
        state.autoDemoted.insert(proof)
        state.autoProven.remove(proof)
    }

    // MARK: Relaunch

    /// When a quit request that has had no effect is repeated, in seconds after the first one.
    /// Measured: a request that reaches an app while it is still starting can go nowhere. The
    /// repeats are the same graceful request; nothing is ever escalated.
    static func askAgainAfter(_ timing: Timing) -> [Double] {
        [min(3, timing.quitTimeout / 4), timing.quitTimeout / 2]
    }

    /// Starts quitting the instances that run in the wrong zone. `false` when there are none.
    @discardableResult
    private static func startRelaunch(_ b: BundleID, source: RelaunchSource, urls: [String],
                                      _ state: inout EngineState, _ config: Config, _ world: World,
                                      _ actions: inout [Action]) -> Bool {
        guard state.intents[b] == nil, state.pendingLaunches[b] == nil else { return false }
        let wanted = want(b, state, config, world)
        // Nothing is quit for a zone the reopen could not give it.
        guard canDeliver(wanted, config, world) else { return false }
        // Instances in the right zone and external instances are never touched.
        let victims = instances(of: b, world).filter {
            !isExternal($0, state, world) && !runs($0, with: wanted, state, config, world)
        }
        guard let first = victims.first else { return false }
        let replay = (state.ledger[first.key]?.args ?? []).filter { !toolArguments.contains($0) }
        state.handedOver[b] = nil       // a hand-over belongs to the promise it was made for
        state.intents[b] = Intent(createdAt: world.now, bundlePath: first.bundlePath, source: source,
                                  phase: .terminating(since: world.now), victims: victims.map(\.key),
                                  urls: urls, args: replay)
        for v in victims { actions.append(.terminate(v.key)) }
        return true
    }

    private static func issueLaunch(_ b: BundleID, path: String, urls: [String], args: [String], hidden: Bool,
                                    warm: Bool, source: RelaunchSource?, clean: Bool, isRelaunch: Bool,
                                    _ state: inout EngineState, _ config: Config, _ world: World,
                                    _ actions: inout [Action]) {
        let wanted = want(b, state, config, world)
        var environment: [String: String] = [:]
        if passesZone(wanted, config, world) {
            // Last line of defence: only a name that is safe to pass ever reaches an app's environment.
            if ZoneCatalog.isPassable(wanted) {
                environment = ["TZ": wanted, "__XPC_TZ": wanted]
            } else {
                actions.append(.log("the zone wanted for \(b) is not a valid identifier; it is started without one"))
            }
        }
        var arguments = args
        if isRelaunch, AppFamily.of(b) == .chromium, !arguments.contains(restoreSessionFlag) {
            arguments.append(restoreSessionFlag)
        }
        let pre = Set(instances(of: b, world).map(\.key.pid))
        let opID = state.nextOpID
        state.nextOpID += 1
        var pending = PendingLaunch(opID: opID, pre: pre, openedAt: world.now, tz: environment["TZ"],
                                    args: arguments, warm: warm, source: source, clean: clean)
        if isRelaunch { pending.handOver = state.handedOver[b] }
        // When the only instances left are foreign ones in the wrong zone, the open has to ask for a
        // new instance or LaunchServices would hand it, and its URLs, to one of them. For a start
        // the user asks for, an instance in the right zone is exactly where it should land. A
        // reopen is different: it brings back the instance the tool quit, and that is never left
        // to an instance of somebody else, whatever zone that one runs in.
        let running = instances(of: b, world)
        let newInstance = !running.isEmpty && running.allSatisfy {
            isForeign($0, state) && (isRelaunch || !runs($0, with: wanted, state, config, world))
        }
        pending.newInstance = newInstance
        state.pendingLaunches[b] = pending
        actions.append(.launch(LaunchRequest(opID: opID, bundleID: b, bundlePath: path, environment: environment,
                                             arguments: arguments, urls: urls, hidden: hidden, newInstance: newInstance)))
    }

    private static func advanceIntents(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let alive = Set(world.procs.map(\.key))
        defer {
            // A hand-over by an earlier run matters as long as its promise does.
            state.handedOver = state.handedOver.filter { state.intents[$0.key] != nil }
            // The count belongs to a quit that is under way and to nothing else.
            state.quitAsks = state.quitAsks.filter { entry in
                if case .terminating? = state.intents[entry.key]?.phase { return true }
                return false
            }
        }
        for b in state.intents.keys.sorted() {
            guard var intent = state.intents[b] else { continue }
            let victimsAlive = intent.victims.contains { alive.contains($0) }
            switch intent.phase {
            case .terminating(let since):
                if !victimsAlive {
                    intent.phase = .reopening(at: world.now + config.timing.reopenDelay)
                } else if world.now >= since + config.timing.quitTimeout {
                    // No further events are sent. A terminate() that did not work also takes automatic
                    // repair away from this app, and whoever passed addresses is told they were dropped.
                    intent.phase = .waitingQuit
                    intent.wentWaiting = true
                    intent.urls = []
                    demote(b, &state, world)
                    actions.append(.report(AppReport(b, .waitingForQuit)))
                } else {
                    let asked = state.quitAsks[b] ?? 1
                    let again = askAgainAfter(config.timing)
                    if asked <= again.count, world.now >= since + again[asked - 1] {
                        for key in intent.victims where alive.contains(key) { actions.append(.terminate(key)) }
                        state.quitAsks[b] = asked + 1
                    }
                }
                state.intents[b] = intent
            case .waitingQuit:
                if !victimsAlive {
                    intent.phase = .reopening(at: world.now + config.timing.reopenDelay)
                    state.intents[b] = intent
                } else if world.now >= intent.createdAt + config.timing.intentExpiry {
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.expired))))
                }
            case .launching(let since, _):
                // Normally ended by the launch's completion. Without one, the promise lapses.
                if world.now >= since + config.timing.intentExpiry {
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.expired))))
                }
            case .awaitingUser:
                if instances(of: b, world).contains(where: { !isForeign($0, state) }) {
                    // The app is back anyway: the question is moot. It may be back because the
                    // reopen that was handed to the system went through after all (a dialog was
                    // answered; "failed" was not the last word), or because the user started it,
                    // which is the likelier of the two. Which, cannot be told where the
                    // environment cannot be read: nothing is claimed about such an instance, and
                    // it is not quit again as a start from outside either. The user decides.
                    if let handed = state.handedOver[b], let made = product(of: handed, b, state, config, world) {
                        state.contested.insert(made.key)
                    }
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.alreadyRunning))))
                } else if world.now >= intent.createdAt + config.timing.intentExpiry {
                    state.intents[b] = nil
                    actions.append(.report(AppReport(b, .abandoned(.expired))))
                }
            case .reopening:
                break
            }

            guard let current = state.intents[b], case .reopening(let at) = current.phase, world.now >= at else { continue }
            guard !isSuspended(state, world) else { continue }
            guard !reopenIsHeld(b, dueSince: at, state, config, world) else { continue }
            let others = instances(of: b, world).filter { !isForeign($0, state) }
            if !others.isEmpty {
                // Someone else already started the app again: nothing to launch. That instance is evaluated on its own.
                state.intents[b] = nil
                actions.append(.report(AppReport(b, .abandoned(.alreadyRunning))))
                continue
            }
            // The tool quit this app, so it reopens it, with the zone that is wanted now,
            // even if the rule was deleted or the master switch turned off in the meantime.
            // The promise stays until the launch has completed: a tool that dies in between still knows.
            issueLaunch(b, path: current.bundlePath, urls: current.urls, args: current.args, hidden: false, warm: false,
                        source: current.source, clean: !current.wentWaiting, isRelaunch: true,
                        &state, config, world, &actions)
            var launching = current
            launching.phase = .launching(since: world.now, tz: state.pendingLaunches[b]?.tz)
            launching.urls = []
            state.intents[b] = launching
        }
    }

    /// A reopen that is due waits a moment longer in two cases; both are expected to end by
    /// themselves within seconds, and the planner looks again every second while one holds.
    /// Neither is waited for longer than `reopenHoldLimit`: an app the tool quit is not left
    /// closed, and its row busy, for a state that does not end.
    /// - An instance has just appeared whose arguments cannot be read yet: whether it is the
    ///   user's own start or somebody else's is not known, and a second instance must not be
    ///   started next to the user's.
    /// - The app has no rule (it comes back without a zone of its own) and the login session
    ///   holds a zone for a moment only: it would inherit that zone for as long as it runs.
    static func reopenIsHeld(_ b: BundleID, dueSince: Timestamp, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        guard world.now < dueSince + min(reopenHoldLimit, config.timing.launchTimeout) else { return false }
        if instances(of: b, world).contains(where: { $0.parentIsLaunchd == true && $0.extraArgs == nil && state.ledger[$0.key] == nil }) {
            return true
        }
        return world.sessionZoneIsTransient && target(b, state, config, world) == nil
    }

    // MARK: Observe

    private static func observe(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let alive = Set(world.procs.map(\.key))
        state.seen = state.seen.intersection(alive)
        // Remembered while the process lives, and at least for as long as a late completion that
        // names it can still arrive.
        state.contested = state.contested.filter { alive.contains($0) || world.now < $0.start + config.timing.intentExpiry }
        state.settled = state.settled.filter { alive.contains($0) || world.now < $0.start + config.timing.intentExpiry }
        // The completion of a launch can arrive before the process list shows the new process, so
        // an entry is not dropped for being absent until it has had time to show up.
        state.ledger = state.ledger.filter {
            alive.contains($0.key) || world.now - $0.value.launchedAt < config.timing.ledgerGrace
        }

        // The age limit is relaxed once, and only when the tool itself started with the login:
        // that is the case of apps the system restored before the tool was running.
        var relaxedSince: Timestamp?
        if state.firstEnumerationPending, let login = world.loginTime,
           world.toolStart - login <= config.timing.loginGrace {
            relaxedSince = login
        }

        for p in world.procs.sorted(by: { $0.key.start < $1.key.start }) {
            let b = p.bundleID
            // While the tool itself is quitting or starting this app, leave its processes alone;
            // they stay "new" and are evaluated once the operation is over.
            if operationInProgress(b, state) { continue }
            let isNew = !state.seen.contains(p.key)
            state.seen.insert(p.key)
            guard isNew else { continue }
            guard classify(p, state, config, world) == .needsRelaunch else { continue }
            // The self-check runs an instance of this app itself, with a zone of its own, and
            // quits it again. That is no cold start by the user. It has been looked at now, so
            // it is not repaired later either, should it outlast the check.
            guard !world.underCheck.contains(b) else { continue }
            // While a logout may be in progress, or the tool itself is about to exit, quitting an
            // app would leave it closed. It stays flagged; nothing is started on its account.
            guard !isSuspended(state, world), !state.draining else { continue }
            // It may be the product of a launch of ours whose completion is overdue.
            let maybeOurs = state.lateLaunches.values.contains { $0.bundleID == b && $0.pending.couldHaveMade(p.key) }
            guard !maybeOurs else { continue }
            // A process that two of the tool's own launches ended in is no cold start outside
            // the tool either: it is flagged, and whether to restart it is left to the user.
            guard !state.contested.contains(p.key) else { continue }
            // Only a cold start outside the tool is repaired automatically.
            guard state.ledger[p.key] == nil, isOrdinaryStart(p), instances(of: b, world).count == 1 else { continue }
            // And never on a guess: whether this process followed a change of the system zone is
            // not known, so it is flagged for the user and left running.
            guard otherCandidate(p, state, config, world) == nil else { continue }
            guard autoAllowed(p, state, config, world) else { continue }
            let age = world.now - p.key.start
            let young = age < config.timing.repairWindow
            let restoredAtLogin = relaxedSince.map { p.key.start >= $0 } ?? false
            guard young || restoredAtLogin else { continue }
            if hasOverdueReopen(b, state) { state.intents[b] = nil }
            guard state.intents[b] == nil else { continue }

            var starts = (state.guardState.autoStarts[b] ?? []).filter { world.now - $0 < config.timing.guardWindow }
            if starts.count >= config.timing.guardLimit - 1 {
                state.guardState.autoStarts[b] = starts
                state.guardState.paused.insert(b)
                continue
            }
            starts.append(world.now)
            state.guardState.autoStarts[b] = starts
            startRelaunch(b, source: .auto, urls: [], &state, config, world, &actions)
        }
        state.firstEnumerationPending = false
    }

    // MARK: Keep-warm

    static func warmEligible(_ b: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        guard config.enabled, config.syncEnabled, config.rules[b]?.keepWarm == true else { return false }
        guard state.intents[b] == nil || hasOverdueReopen(b, state), state.pendingLaunches[b] == nil else { return false }
        guard !state.guardState.warmPaused.contains(b), !isSuspended(state, world), !state.draining else { return false }
        guard let t = target(b, state, config, world), !same(t, carrierZone(config, world)) else { return false }
        // Never a hidden instance in a zone other than the wanted one.
        guard ZoneCatalog.isPassable(t) else { return false }
        if verifyResult(b, .explicitEnv, state, world) == .fail { return false }
        return true
    }

    private static func keepWarm(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let running = Set(world.procs.map(\.bundleID))
        for b in state.runningBundles.subtracting(running) {
            // The last instance of b just exited.
            if let warmedAt = state.lastWarmLaunch[b] {
                if state.intents[b] != nil {
                    // The tool itself asked it to quit, for a restart: that says nothing about
                    // whether the user wants the app kept warm.
                } else if world.now - warmedAt < config.timing.keepWarmQuickQuit {
                    let n = (state.guardState.warmQuickQuits[b] ?? 0) + 1
                    state.guardState.warmQuickQuits[b] = n
                    if n >= 2 { state.guardState.warmPaused.insert(b) }
                } else {
                    state.guardState.warmQuickQuits[b] = nil
                }
                state.lastWarmLaunch[b] = nil
            }
            if warmEligible(b, state, config, world) {
                state.warmDue[b] = world.now + config.timing.keepWarmDelay
            }
        }
        for b in running {
            state.warmDue[b] = nil
            state.warmChecking.remove(b)
        }
        state.runningBundles = running

        for b in state.warmDue.keys.sorted() {
            guard let due = state.warmDue[b], world.now >= due else { continue }
            if isSuspended(state, world) { continue }
            state.warmDue[b] = nil
            guard warmEligible(b, state, config, world), world.appPaths[b] != nil else { continue }
            // Never start a browser in the background without knowing the exit is up: ask for a fresh check first.
            state.warmChecking.insert(b)
            actions.append(.requestExitCheck(b))
        }
    }

    // MARK: Wake-up

    private static func scheduleWake(_ state: EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        var deadlines: [Timestamp] = [world.now + config.timing.observeInterval]
        for (b, intent) in state.intents {
            // A reopen that is due and held is looked at again in a second.
            if case .reopening(let at) = intent.phase, world.now >= at, !isSuspended(state, world),
               reopenIsHeld(b, dueSince: at, state, config, world) {
                deadlines.append(world.now + 1)
            }
        }
        for intent in state.intents.values {
            switch intent.phase {
            case .terminating(let since):
                deadlines.append(since + config.timing.quitTimeout)
                deadlines.append(contentsOf: askAgainAfter(config.timing).map { since + $0 })
            case .waitingQuit: deadlines.append(intent.createdAt + config.timing.intentExpiry)
            case .reopening(let at): deadlines.append(at)
            case .launching(let since, _): deadlines.append(since + config.timing.intentExpiry)
            case .awaitingUser: deadlines.append(intent.createdAt + config.timing.intentExpiry)
            }
        }
        for pending in state.pendingLaunches.values { deadlines.append(pending.openedAt + config.timing.launchTimeout) }
        deadlines.append(contentsOf: state.warmDue.values)
        if let until = state.suspendedUntil, until > world.now { deadlines.append(until) }
        if let next = deadlines.filter({ $0 > world.now }).min() {
            actions.append(.wake(at: next))
        }
    }

    // MARK: Rows for the UI

    /// Apps whose restart button is meaningful right now: the whole app needs a restart, or one of
    /// its instances does next to another that is right.
    public static func pendingRelaunch(_ state: EngineState, config: Config, world: World) -> [BundleID] {
        rows(state, config: config, world: world)
            .filter { $0.status == .needsRelaunch || $0.status == .paused || $0.pendingInstances > 0 }
            .map(\.bundleID)
    }

    /// Whether some instance the tool is responsible for runs in another zone than the wanted one
    /// right now. This is about processes, not rows: an app the tool is only waiting to reopen
    /// is not running at all, and an instance in the wrong zone next to a right one is.
    public static func wrongZoneRunning(_ state: EngineState, config: Config, world: World) -> Bool {
        world.procs.contains { p in
            switch classify(p, state, config, world) {
            case .needsRelaunch, .ineffective: return true
            case .stale: return p.isRegularApp
            case .active, .unmanaged, .external: return false
            }
        }
    }

    public static func rows(_ state: EngineState, config: Config, world: World) -> [AppRow] {
        var bundles = Set(config.rules.keys)
        // Apps without a rule appear only when they still carry a zone the tool or a carrier gave them.
        for p in world.procs where config.rules[p.bundleID] == nil && p.isRegularApp {
            if classify(p, state, config, world) == .stale { bundles.insert(p.bundleID) }
        }
        // And every app the tool has quit and still owes a reopen, or is starting right now.
        bundles.formUnion(state.intents.keys)
        bundles.formUnion(state.pendingLaunches.keys)
        return bundles.sorted().map { row($0, state, config, world) }
    }

    static func row(_ b: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> AppRow {
        let t = target(b, state, config, world)
        let warmPaused = state.guardState.warmPaused.contains(b)
        var out = AppRow(bundleID: b, status: .notRunning, target: t, keepWarmPaused: warmPaused)

        let all = instances(of: b, world)
        let statuses = all.map { classify($0, state, config, world) }
        out.externalInstances = statuses.filter { $0 == .external }.count

        if state.pendingLaunches[b] != nil {
            out.status = .relaunching
            return out
        }
        if let intent = state.intents[b] {
            switch intent.phase {
            case .terminating, .reopening:
                out.status = .relaunching
                return out
            case .waitingQuit:
                out.status = .waitingQuit
                return out
            case .awaitingUser:
                out.status = .needsRelaunch
                return out
            case .launching:
                // Only reached when the launch is overdue: show what is actually there.
                break
            }
        }

        let own = statuses.filter { $0 != .external }
        guard !own.isEmpty else { return out }
        let pending = own.filter { $0 == .needsRelaunch }.count

        let levels: [Evidence] = own.compactMap { if case .active(let level) = $0 { return level } else { return nil } }
        // With several instances in the right zone the row claims no more than the least certain one.
        if let weakest = levels.min(by: { $0.certainty < $1.certainty }) {
            out.status = .active(weakest)
            out.pendingInstances = pending
        } else if own.contains(.ineffective) {
            out.status = .ineffective
            out.pendingInstances = pending
        } else if pending > 0 {
            out.status = state.guardState.paused.contains(b) ? .paused : .needsRelaunch
            out.pendingInstances = pending - 1
        } else if own.contains(.stale) {
            out.status = .stale
        } else {
            out.status = .unmanaged
        }
        return out
    }
}

/// The part of the engine state that is written to disk, used to decide when to persist.
private struct Persisted: Equatable {
    var ledger: [ProcKey: LedgerEntry]
    var intents: [BundleID: Intent]
    var epochs: [EpochEntry]
    var verify: [VerifyKey: VerifyResult]
    var guardState: GuardState
    var syncedZone: ZoneID?
    var autoProven: Set<String>
    var autoDemoted: Set<String>
    var cleanShutdown: Bool
    var lastSystemZone: ZoneID?
    var contested: Set<ProcKey>

    init(_ s: EngineState) {
        ledger = s.ledger
        intents = s.intents
        epochs = s.epochs
        verify = s.verify
        guardState = s.guardState
        syncedZone = s.syncedZone
        autoProven = s.autoProven
        autoDemoted = s.autoDemoted
        cleanShutdown = s.cleanShutdown
        lastSystemZone = s.lastSystemZone
        contested = s.contested
    }
}
