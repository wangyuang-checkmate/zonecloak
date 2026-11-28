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

    /// The zone that apps without a rule read: the session variable in scope B, otherwise the system zone.
    public static func carrierZone(_ config: Config, _ world: World) -> ZoneID {
        if config.carrier == .session, let z = world.sessionZone { return z }
        return world.systemZone
    }

    public static func realZone(_ config: Config, _ world: World) -> ZoneID {
        if config.carrier == .system, let home = config.homeZone { return home }
        return world.systemZone
    }

    public static func activeZone(_ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        if config.carrier == .system { return world.systemZone }
        if config.syncEnabled, let z = state.syncedZone { return z }
        return config.manualZone
    }

    /// The zone a rule asks for, or `nil` when the app is not managed.
    public static func target(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID? {
        guard config.enabled, let rule = config.rules[bundleID] else { return nil }
        switch rule.mode {
        case .follow: return activeZone(state, config, world)
        case .fixed(let z): return z
        case .real: return realZone(config, world)
        }
    }

    /// The zone an instance of this app should have right now, managed or not.
    public static func want(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        target(bundleID, state, config, world) ?? carrierZone(config, world)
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

    /// The system zone a process without an explicit TZ is taken to have. Apps shown to follow
    /// system zone changes live get the current zone; all others keep the zone that was in effect when they started.
    static func systemZone(for p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        if config.liveFollow.contains(p.bundleID) { return world.systemZone }
        for entry in state.epochs.sorted(by: { $0.time < $1.time }) where entry.time > p.key.start {
            if case .systemZone(let from, _) = entry.event { return from }
        }
        return world.systemZone
    }

    static func ambient(_ p: Proc, _ state: EngineState, _ config: Config, _ world: World) -> ZoneID {
        sessionZone(at: p.key.start, state) ?? systemZone(for: p, state, config, world)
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

    /// How the zone reached (or failed to reach) this particular process.
    static func injection(of p: Proc, _ state: EngineState, _ config: Config) -> Injection {
        let sessionAtBirth = sessionZone(at: p.key.start, state)
        switch p.env {
        case .readable(let tz, _):
            if let tz = tz { return tz == sessionAtBirth ? .sessionVar : .explicitEnv }
        case .unreadable:
            if state.ledger[p.key]?.tz != nil { return .explicitEnv }
            if sessionAtBirth != nil { return .sessionVar }
        }
        return config.carrier == .system ? .systemZone : .none
    }

    /// How the wanted zone would reach a freshly started instance of this app.
    static func plannedInjection(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Injection {
        if want(bundleID, state, config, world) != carrierZone(config, world) { return .explicitEnv }
        switch config.carrier {
        case .none: return .none
        case .session: return .sessionVar
        case .system: return .systemZone
        }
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
        let a = actual(p, state, config, world)
        guard let t = target(b, state, config, world) else {
            return a == carrierZone(config, world) ? .unmanaged : .stale
        }
        let own = injection(of: p, state, config)
        if a == t {
            if verifyResult(b, own, state, world) == .fail { return .ineffective }
            return .active(evidence(p, target: t, injection: own, state, world))
        }
        if verifyResult(b, plannedInjection(b, state, config, world), state, world) == .fail { return .ineffective }
        if state.ledger[p.key] == nil && !isOrdinaryStart(p) && instances(of: b, world).count > 1 {
            return .external
        }
        return .needsRelaunch
    }

    static func evidence(_ p: Proc, target t: ZoneID, injection: Injection, _ state: EngineState, _ world: World) -> Evidence {
        if injection == .none { return .native }
        if verifyResult(p.bundleID, injection, state, world) == .pass { return .verified }
        switch p.env {
        case .readable(let tz, let hasTZFILE):
            if tz == t && !hasTZFILE { return .injected }
        case .unreadable:
            if state.ledger[p.key]?.tz == t { return .injected }
        }
        return .presumed
    }

    /// Whether an instance the tool is responsible for runs with a zone other than the wanted one.
    /// Nothing is ever handed to such an instance.
    public static func hasWrongZoneInstance(_ bundleID: BundleID, _ state: EngineState, _ config: Config, _ world: World) -> Bool {
        let wanted = want(bundleID, state, config, world)
        return instances(of: bundleID, world).contains { !isForeign($0, state) && actual($0, state, config, world) != wanted }
    }

    /// Whether the tool is in the middle of quitting or starting this app.
    public static func isBusy(_ bundleID: BundleID, _ state: EngineState) -> Bool {
        state.intents[bundleID] != nil || state.pendingLaunches[bundleID] != nil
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
            case .waitingQuit, .awaitingUser: return false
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
            state.suspendedUntil = nil
            let alive = Set(world.procs.map(\.key))
            state.ledger = state.ledger.filter { alive.contains($0.key) }
            for (b, intent) in state.intents {
                guard afterCrash else { state.intents[b] = nil; continue }
                var intent = intent
                if world.now - intent.createdAt <= config.timing.crashIntentGrace {
                    let victimsAlive = intent.victims.contains { alive.contains($0) }
                    if victimsAlive {
                        intent.phase = .waitingQuit
                        intent.wentWaiting = true
                    } else {
                        intent.phase = .reopening(at: world.now)
                    }
                } else {
                    intent.phase = .awaitingUser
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
            if case .systemZone = epoch, config.carrier != .system { break }
            state.epochs.append(EpochEntry(time: world.now, event: epoch))

        case .syncCommitted(let zone):
            state.syncedZone = zone

        case .launchCompleted(let b, let opID, let outcome):
            guard let pending = state.pendingLaunches[b], pending.opID == opID else { break }
            state.pendingLaunches[b] = nil
            if let key = outcome.key, !pending.pre.contains(key.pid), key.start >= pending.openedAt {
                state.ledger[key] = LedgerEntry(tz: pending.tz, args: pending.args, launchedAt: world.now, warm: pending.warm)
                if pending.warm { state.lastWarmLaunch[b] = world.now }
                if pending.source == .manual && pending.clean {
                    // One clean, user-triggered restart on this OS build: automatic repair may be used from now on.
                    let proof = proofKey(b, world)
                    state.autoProven.insert(proof)
                    state.autoDemoted.remove(proof)
                }
            } else if let error = outcome.error {
                actions.append(.log("launch of \(b) failed: \(error)"))
            }
            // Otherwise the open landed on an instance that already existed: nothing is recorded,
            // and that instance is evaluated below as a process the tool did not start.

        case .terminateRefused(let key):
            if let p = world.procs.first(where: { $0.key == key }) {
                demote(p.bundleID, &state, world)
            }

        case .userRelaunch(let b, let urls):
            startRelaunch(b, source: .manual, urls: urls, &state, config, world, &actions)

        case .userCancelRelaunch(let b):
            if let intent = state.intents[b] {
                switch intent.phase {
                case .waitingQuit, .awaitingUser: state.intents[b] = nil
                case .terminating, .reopening: break
                }
            }

        case .userLaunch(let b, let path, let urls, let args):
            // A start by the user ends any keep-warm pause.
            state.guardState.warmPaused.remove(b)
            state.guardState.warmQuickQuits[b] = nil
            state.warmDue[b] = nil
            state.warmChecking.remove(b)
            guard !operationInProgress(b, state) else { break }
            let running = instances(of: b, world)
            let wanted = want(b, state, config, world)
            let wrong = running.contains {
                !isForeign($0, state) && actual($0, state, config, world) != wanted
            }
            if wrong {
                // Never deliver a URL to an instance running in the wrong zone.
                actions.append(.log("not launching \(b): an instance is running in the wrong zone"))
                break
            }
            issueLaunch(b, path: path, urls: urls, args: args, hidden: false, warm: false, source: nil, clean: false,
                        isRelaunch: false, &state, config, world, &actions)

        case .userResume(let b):
            state.guardState.paused.remove(b)
            state.guardState.autoStarts[b] = nil

        case .userPauseWarm(let b):
            state.guardState.warmPaused.insert(b)
            state.warmDue[b] = nil
            state.warmChecking.remove(b)

        case .powerOff:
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
            if reopen {
                intent.phase = .reopening(at: world.now)
                state.intents[b] = intent
            } else {
                state.intents[b] = nil
            }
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

    private static func startRelaunch(_ b: BundleID, source: RelaunchSource, urls: [String],
                                      _ state: inout EngineState, _ config: Config, _ world: World,
                                      _ actions: inout [Action]) {
        guard state.intents[b] == nil, state.pendingLaunches[b] == nil else { return }
        let wanted = want(b, state, config, world)
        // Instances in the right zone and external instances are never touched.
        let victims = instances(of: b, world).filter {
            classify($0, state, config, world) != .external && actual($0, state, config, world) != wanted
        }
        guard let first = victims.first else { return }
        let replay = (state.ledger[first.key]?.args ?? []).filter { !toolArguments.contains($0) }
        state.intents[b] = Intent(createdAt: world.now, bundlePath: first.bundlePath, source: source,
                                  phase: .terminating(since: world.now), victims: victims.map(\.key),
                                  urls: urls, args: replay)
        for v in victims { actions.append(.terminate(v.key)) }
    }

    private static func issueLaunch(_ b: BundleID, path: String, urls: [String], args: [String], hidden: Bool,
                                    warm: Bool, source: RelaunchSource?, clean: Bool, isRelaunch: Bool,
                                    _ state: inout EngineState, _ config: Config, _ world: World,
                                    _ actions: inout [Action]) {
        let wanted = want(b, state, config, world)
        let environment: [String: String] = wanted == carrierZone(config, world) ? [:] : ["TZ": wanted, "__XPC_TZ": wanted]
        var arguments = args
        if isRelaunch, AppFamily.of(b) == .chromium, !arguments.contains(restoreSessionFlag) {
            arguments.append(restoreSessionFlag)
        }
        let pre = Set(instances(of: b, world).map(\.key.pid))
        let opID = state.nextOpID
        state.nextOpID += 1
        state.pendingLaunches[b] = PendingLaunch(opID: opID, pre: pre, openedAt: world.now, tz: environment["TZ"],
                                                 args: arguments, warm: warm, source: source, clean: clean)
        // When the only instances left are foreign ones in the wrong zone, the open has to ask for a
        // new instance or LaunchServices would hand it, and its URLs, to one of them. As soon as an
        // instance in the right zone is running, landing on it is exactly what is wanted.
        let running = instances(of: b, world)
        let newInstance = !running.isEmpty && running.allSatisfy {
            isForeign($0, state) && actual($0, state, config, world) != wanted
        }
        actions.append(.launch(LaunchRequest(opID: opID, bundleID: b, bundlePath: path, environment: environment,
                                             arguments: arguments, urls: urls, hidden: hidden, newInstance: newInstance)))
    }

    private static func advanceIntents(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let alive = Set(world.procs.map(\.key))
        for b in state.intents.keys.sorted() {
            guard var intent = state.intents[b] else { continue }
            let victimsAlive = intent.victims.contains { alive.contains($0) }
            switch intent.phase {
            case .terminating(let since):
                if !victimsAlive {
                    intent.phase = .reopening(at: world.now + config.timing.reopenDelay)
                } else if world.now - since >= config.timing.quitTimeout {
                    // No further events are sent. A terminate() that did not work also takes automatic repair away from this app.
                    intent.phase = .waitingQuit
                    intent.wentWaiting = true
                    demote(b, &state, world)
                }
                state.intents[b] = intent
            case .waitingQuit:
                if !victimsAlive {
                    intent.phase = .reopening(at: world.now + config.timing.reopenDelay)
                    state.intents[b] = intent
                } else if world.now - intent.createdAt >= config.timing.intentExpiry {
                    state.intents[b] = nil
                }
            case .reopening, .awaitingUser:
                break
            }

            guard let current = state.intents[b], case .reopening(let at) = current.phase, world.now >= at else { continue }
            guard !isSuspended(state, world) else { continue }
            state.intents[b] = nil
            let others = instances(of: b, world).filter { !isForeign($0, state) }
            if !others.isEmpty {
                // Someone else already started the app again: nothing to launch. That instance is evaluated on its own.
                continue
            }
            // The tool quit this app, so it reopens it, with the zone that is wanted now,
            // even if the rule was deleted or the master switch turned off in the meantime.
            issueLaunch(b, path: current.bundlePath, urls: current.urls, args: current.args, hidden: false, warm: false,
                        source: current.source, clean: !current.wentWaiting, isRelaunch: true,
                        &state, config, world, &actions)
        }
    }

    // MARK: Observe

    private static func observe(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let alive = Set(world.procs.map(\.key))
        state.seen = state.seen.intersection(alive)
        state.ledger = state.ledger.filter { alive.contains($0.key) }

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
            // Only a cold start outside the tool is repaired automatically.
            guard state.ledger[p.key] == nil, isOrdinaryStart(p), instances(of: b, world).count == 1 else { continue }
            guard autoAllowed(p, state, config, world) else { continue }
            let age = world.now - p.key.start
            let young = age < config.timing.repairWindow
            let restoredAtLogin = relaxedSince.map { p.key.start >= $0 } ?? false
            guard young || restoredAtLogin else { continue }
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
        guard state.intents[b] == nil, state.pendingLaunches[b] == nil else { return false }
        guard !state.guardState.warmPaused.contains(b), !isSuspended(state, world) else { return false }
        guard let t = target(b, state, config, world), t != carrierZone(config, world) else { return false }
        if verifyResult(b, .explicitEnv, state, world) == .fail { return false }
        return true
    }

    private static func keepWarm(_ state: inout EngineState, _ config: Config, _ world: World, _ actions: inout [Action]) {
        let running = Set(world.procs.map(\.bundleID))
        for b in state.runningBundles.subtracting(running) {
            // The last instance of b just exited.
            if let warmedAt = state.lastWarmLaunch[b] {
                if world.now - warmedAt < config.timing.keepWarmQuickQuit {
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
        for intent in state.intents.values {
            switch intent.phase {
            case .terminating(let since): deadlines.append(since + config.timing.quitTimeout)
            case .waitingQuit: deadlines.append(intent.createdAt + config.timing.intentExpiry)
            case .reopening(let at): deadlines.append(at)
            case .awaitingUser: break
            }
        }
        deadlines.append(contentsOf: state.warmDue.values)
        if let until = state.suspendedUntil, until > world.now { deadlines.append(until) }
        if let next = deadlines.filter({ $0 > world.now }).min() {
            actions.append(.wake(at: next))
        }
    }

    // MARK: Rows for the UI

    /// Apps whose restart button is meaningful right now.
    public static func pendingRelaunch(_ state: EngineState, config: Config, world: World) -> [BundleID] {
        rows(state, config: config, world: world).filter { $0.status == .needsRelaunch || $0.status == .paused }.map(\.bundleID)
    }

    public static func rows(_ state: EngineState, config: Config, world: World) -> [AppRow] {
        var bundles = Set(config.rules.keys)
        // Apps without a rule appear only when they still carry a zone the tool or a carrier gave them.
        for p in world.procs where config.rules[p.bundleID] == nil && p.isRegularApp {
            if classify(p, state, config, world) == .stale { bundles.insert(p.bundleID) }
        }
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
            case .terminating, .reopening: out.status = .relaunching
            case .waitingQuit: out.status = .waitingQuit
            case .awaitingUser: out.status = .needsRelaunch
            }
            return out
        }

        let own = statuses.filter { $0 != .external }
        guard !own.isEmpty else { return out }
        let pending = own.filter { $0 == .needsRelaunch }.count

        if let activeStatus = own.first(where: { if case .active = $0 { return true } else { return false } }),
           case .active(let evidence) = activeStatus {
            out.status = .active(evidence)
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
    }
}
