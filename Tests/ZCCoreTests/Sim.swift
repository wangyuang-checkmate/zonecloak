import Foundation
@testable import ZCCore

/// A deterministic stand-in for the macOS platform layer, used to drive `Planner` through whole scenarios.
///
/// It keeps a table of fake processes, carries out the actions the planner returns the way
/// LaunchServices and the apps would (a graceful quit makes the process disappear, a launch creates
/// a process and calls back), and honours `.wake(at:)` when the clock is advanced.
final class Sim {
    var state = EngineState()
    var config: Config
    var world: World

    /// Every action the planner asked for, in order.
    private(set) var actions: [Action] = []
    /// Every outcome the planner reported, in order.
    private(set) var reports: [AppReport] = []

    // Behaviour of the simulated apps.
    /// Apps that ignore a graceful quit (for example because a save dialog is open).
    var refusesQuit: Set<BundleID> = []
    /// How many quit requests to an app go nowhere before one is acted on (an app that is still
    /// busy starting can lose a request).
    var losesQuitRequests: [BundleID: Int] = [:]
    /// Apps that are slow to quit and whose system answers a request repeated meanwhile with
    /// "not sent", as it does for an app that is already on its way out.
    var refusesRepeatedQuit: Set<BundleID> = []
    /// Apps that start themselves again through LaunchServices, without TZ, as soon as they exit.
    var respawnsClean: Set<BundleID> = []
    /// Apps whose environment cannot be read back (SIP on and a restricted target).
    var envUnreadable: Set<BundleID> = []
    /// Seconds between a graceful quit request and the process exiting.
    var quitDelay: Double = 0.5
    /// Answer given to a keep-warm exit check.
    var exitConfirmed = true
    /// When `false`, the "processes changed" notification arrives before the launch completion callback.
    var completionFirst = true
    /// When set, the next launch fails with this error and no process is created.
    var nextLaunchError: String?
    /// When `true`, a launch is accepted but nothing happens (no process, no callback) until
    /// `completeHeldLaunches()`: the app is stuck behind a system dialog nobody has answered yet.
    var holdLaunches = false
    private(set) var heldLaunches: [LaunchRequest] = []

    private var nextPID: Int32 = 1000
    private var queue: [Event] = []
    private var draining = false
    private var pendingExits: [(at: Timestamp, key: ProcKey)] = []
    private var requestedWake: Timestamp?

    static let chrome = "com.google.Chrome"
    static let firefox = "org.mozilla.firefox"
    static let safari = "com.apple.Safari"
    static let word = "com.microsoft.Word"
    static let notes = "com.apple.Notes"
    static let probe = "app.zonecloak.ZCProbe"

    init(manualZone: ZoneID = "Asia/Tokyo", systemZone: ZoneID = "Asia/Shanghai", now: Timestamp = 1_000_000) {
        config = Config(manualZone: manualZone)
        world = World(now: now, systemZone: systemZone, loginTime: now - 3600, toolStart: now, osBuild: "26A1")
    }

    // MARK: Setup helpers

    func rule(_ b: BundleID, _ mode: RuleMode = .follow, enforce: Enforce = .ask, keepWarm: Bool = false) {
        config.rules[b] = Rule(mode: mode, enforce: enforce, keepWarm: keepWarm)
        world.appPaths[b] = Sim.path(b)
        world.appVersions[b] = "1.0"
    }

    static func path(_ b: BundleID) -> String { "/Applications/\(b).app" }

    /// Sends `.toolStarted`, as the first evaluation after launch.
    func start(afterCrash: Bool = false) {
        world.toolStart = world.now
        send(.toolStarted(afterCrash: afterCrash))
    }

    // MARK: Things that happen outside the tool

    /// An instance appears that the tool did not start: a Dock click, a link, a test driver, a login restore.
    /// `tz` is what its environment carries. In scope B it inherits the session variable unless told otherwise.
    @discardableResult
    func coldStart(_ b: BundleID, tz: String? = nil, parentIsLaunchd: Bool = true, extraArgs: [String] = [],
                   startedAgo: Double = 0, notify: Bool = true) -> ProcKey {
        let inherited = tz ?? world.sessionZone
        let key = addProc(b, tz: inherited, parentIsLaunchd: parentIsLaunchd, extraArgs: extraArgs,
                          start: world.now - startedAgo)
        if notify { send(.procsChanged) }
        return key
    }

    /// The user (or the app itself) ends this instance.
    func exit(_ key: ProcKey, notify: Bool = true) {
        guard let index = world.procs.firstIndex(where: { $0.key == key }) else { return }
        let b = world.procs[index].bundleID
        world.procs.remove(at: index)
        if respawnsClean.contains(b) {
            _ = addProc(b, tz: nil, parentIsLaunchd: true, extraArgs: [], start: world.now)
        }
        if notify { send(.procsChanged) }
    }

    private func addProc(_ b: BundleID, tz: String?, parentIsLaunchd: Bool?, extraArgs: [String]?, start: Timestamp) -> ProcKey {
        let key = ProcKey(pid: nextPID, start: start)
        nextPID += 1
        let env: EnvRead = envUnreadable.contains(b) ? .unreadable : .readable(tz: tz, hasTZFILE: false)
        world.procs.append(Proc(key: key, bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: parentIsLaunchd,
                                extraArgs: extraArgs, env: env))
        return key
    }

    // MARK: Driving the planner

    func send(_ event: Event) {
        queue.append(event)
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            let produced = Planner.step(&state, config: config, world: world, event: next)
            actions.append(contentsOf: produced)
            for action in produced { perform(action) }
        }
    }

    private func perform(_ action: Action) {
        switch action {
        case .terminate(let key):
            guard let p = world.procs.first(where: { $0.key == key }) else { return }
            if refusesQuit.contains(p.bundleID) { return }
            if let lost = losesQuitRequests[p.bundleID], lost > 0 {
                losesQuitRequests[p.bundleID] = lost - 1
                return
            }
            guard !pendingExits.contains(where: { $0.key == key }) else {
                if refusesRepeatedQuit.contains(p.bundleID) { queue.append(.terminateRefused(key)) }
                return
            }
            pendingExits.append((at: world.now + quitDelay, key: key))

        case .launch(let request):
            if let error = nextLaunchError {
                nextLaunchError = nil
                queue.append(.launchCompleted(bundleID: request.bundleID, opID: request.opID,
                                              outcome: LaunchOutcome(key: nil, error: error)))
                return
            }
            if holdLaunches {
                heldLaunches.append(request)
                return
            }
            deliver(request)

        case .requestExitCheck(let b):
            queue.append(.exitChecked(bundleID: b, confirmed: exitConfirmed))

        case .wake(let at):
            requestedWake = at

        case .report(let report):
            reports.append(report)

        case .persist, .askAboutIntent, .log:
            break
        }
    }

    /// Creates the process a launch asks for (or lands on a running instance) and queues the callback.
    private func deliver(_ request: LaunchRequest) {
        let existing = world.procs.filter { $0.bundleID == request.bundleID }
        let key: ProcKey
        if let landed = existing.first, !request.newInstance {
            // LaunchServices hands the open to an instance that is already running.
            key = landed.key
        } else {
            key = addProc(request.bundleID, tz: request.environment["TZ"] ?? world.sessionZone,
                          parentIsLaunchd: true, extraArgs: request.arguments, start: world.now)
        }
        let completion = Event.launchCompleted(bundleID: request.bundleID, opID: request.opID,
                                               outcome: LaunchOutcome(key: key))
        if completionFirst {
            queue.append(completion)
            queue.append(.procsChanged)
        } else {
            queue.append(.procsChanged)
            queue.append(completion)
        }
    }

    /// The dialog was answered: every held launch goes through now.
    func completeHeldLaunches() {
        let held = heldLaunches
        heldLaunches = []
        for request in held { deliver(request) }
        send(.tick)
    }

    /// Moves the clock forward by `seconds`, stopping at every wake-up the planner asked for and at every pending exit.
    func advance(_ seconds: Double) {
        let end = world.now + seconds
        while true {
            var next = end
            if let wake = requestedWake, wake > world.now, wake < next { next = wake }
            if let exit = pendingExits.map(\.at).min(), exit > world.now, exit < next { next = exit }
            world.now = max(world.now, next)
            let due = pendingExits.filter { $0.at <= world.now }
            pendingExits.removeAll { $0.at <= world.now }
            for item in due { exit(item.key, notify: false) }
            if let wake = requestedWake, wake <= world.now { requestedWake = nil }
            send(due.isEmpty ? .tick : .procsChanged)
            if world.now >= end { break }
        }
    }

    // MARK: Reading results

    func instances(_ b: BundleID) -> [Proc] { world.procs.filter { $0.bundleID == b } }

    func row(_ b: BundleID) -> AppRow {
        Planner.row(b, state, config, world)
    }

    func status(_ key: ProcKey) -> ProcStatus? {
        guard let p = world.procs.first(where: { $0.key == key }) else { return nil }
        return Planner.classify(p, state, config, world)
    }

    var terminated: [ProcKey] {
        actions.compactMap { if case .terminate(let k) = $0 { return k } else { return nil } }
    }

    var launches: [LaunchRequest] {
        actions.compactMap { if case .launch(let r) = $0 { return r } else { return nil } }
    }

    var exitChecks: [BundleID] {
        actions.compactMap { if case .requestExitCheck(let b) = $0 { return b } else { return nil } }
    }

    func clearActions() {
        actions = []
        reports = []
    }

    /// The tool dies and comes back: only what was persisted survives.
    func crashAndRestart() {
        let persisted = state.persisted
        state = EngineState(persisted: persisted) ?? EngineState()
        heldLaunches = []
        start(afterCrash: !persisted.cleanShutdown)
    }
}
