import XCTest
@testable import ZCCore

/// SplitMix64. The sequence depends on the seed only, so every run can be repeated exactly.
///
/// Seed n + 1 draws what seed n draws from its second number on: runs with consecutive seeds
/// share their random numbers, and a campaign over them explores far less than its number of
/// runs suggests. Campaigns therefore take their seeds `ChaosRandom.stride` apart (`spaced`),
/// which is further than any run draws. A single recorded seed means what it always meant.
struct ChaosRandom {
    static let stride: UInt64 = 1_000_003

    /// `count` seeds from `first` on that do not share their random numbers.
    static func spaced(_ first: UInt64, _ count: UInt64, stride: UInt64 = ChaosRandom.stride) -> [UInt64] {
        (0..<count).map { first &+ $0 &* stride }
    }

    private var s: UInt64

    init(seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// One seeded run of the engine against a simulated machine on which things happen in no
/// particular order: apps start and quit by themselves, the user asks for starts and restarts,
/// launches succeed, fail, stall or land on a running instance, the process list lags behind,
/// the session is logged out, the power is cut, and the tool itself dies and comes back with
/// nothing but what it had saved.
///
/// After every planner step the run checks rules taken from the design document (section 3,
/// "engine rules") against the step that was just made. The run knows what the planner cannot
/// know (who really started a process, which zone it really has), so some rules are checked
/// against the truth and not against the planner's own belief.
final class ChaosRun {

    struct Knobs {
        /// The tool is killed, asked to quit, or replaced by a newer version at random moments.
        var crashes = true
        /// The tool can die after saving its state and before carrying out the rest of a step.
        var midStepCrashes = true
        var launchFailures = true
        /// Launches that hang for minutes (a system dialog nobody answers), or for ever.
        var stalls = true
        /// Logouts (cancelled or real) and power cuts.
        var power = true
        /// A new process is not in the process list at once.
        var listLag = true
        /// Instances that are somebody else's children or carry their own arguments.
        var foreign = true
        var configChanges = true
        /// Apps that refuse to quit, quit late, or start themselves again.
        var quirks = true
        /// The engine's time constants. Continuous integration runs with shortened ones.
        var timing = Timing()
        /// Also check the rules that the planner is known to break today (see `pendingRules`).
        var pending = false
    }

    /// Rules that do not hold today, with the finding of the lifecycle review that explains each.
    /// They are only checked when `Knobs.pending` is set, so that a fix can be verified by
    /// switching them on and moving them out of this list.
    static let pendingRules: [String: String] = [:]

    enum OpKind: Equatable {
        case user
        case reopen(Int)
    }

    /// One launch the tool handed to the system.
    struct Op {
        var incarnation: Int
        var id: Int
        var request: LaunchRequest
        var issuedAt: Timestamp
        var pre: Set<Int32>
        var kind: OpKind
        var product: ProcKey?
        /// The promise of this reopen was still on disk when the tool was started again.
        var carried = false
        /// For a reopen that repeats one from an earlier run: when that one was handed over,
        /// and the zone it passed then.
        var repeats: Timestamp?
        var repeatsZone: String?
    }

    /// The truth about one running process.
    struct Body {
        var proc: Proc
        /// What its environment really carries.
        var tz: String?
        /// Index of the tool launch that created it; `nil` for everything else.
        var op: Int?
        /// Whether the process list shows it yet.
        var visible: Bool
    }

    enum Item {
        case exit(ProcKey)
        case open(Int)
        case completion(Int, LaunchOutcome)
        case listed(ProcKey)
    }

    /// One promise ("this app was quit by the tool and will be reopened") as the checker follows it.
    struct Promise {
        var serial: Int
        var manual: Bool
        /// Nothing has happened that would make this restart less than a clean one.
        var clean = true
        /// Addresses that are still to be delivered with the reopen.
        var urls: [String] = []
        var reopenOp: Int?
        /// The completion of another launch was taken for the completion of this reopen (finding
        /// L7); what is reported about this promise from then on is not held against other rules.
        var confused = false
        /// How often its victims have been asked to quit.
        var asks = 1
        /// The reopen that was handed to the system and not heard of again, as the planner
        /// knows it: what was saved when the tool died (also when the launch was saved and
        /// never issued), or a reopen that was answered "failed". It lasts as long as the promise.
        var handedOver: (since: Timestamp, tz: String?)?
    }

    static let apps = [Sim.chrome, Sim.word, Sim.firefox, Sim.probe]
    static let epoch: Timestamp = 1_800_000_000
    static let zones = ["Asia/Tokyo", "America/Los_Angeles"]

    let seed: UInt64
    let knobs: Knobs
    private var rng: ChaosRandom

    // The tool.
    private(set) var state = EngineState()
    private var config = Config(manualZone: "Asia/Tokyo")
    private var world: World
    private var alive = true
    private var incarnation = 0
    private var disk = EngineState().persisted
    private var wake: Timestamp?
    private var inbox: [Event] = []
    private var stepping = false
    private var asks: [BundleID] = []
    /// Set when the tool died by itself; it is started again at this time.
    private var pendingBoot: Timestamp?

    // The machine.
    private var bodies: [Body] = []
    private var nextPID: Int32 = 500
    private var refuses: Set<BundleID> = []
    private var respawns: Set<BundleID> = []
    private var unreadable: Set<BundleID> = []
    private var mergeOnCompletion = true
    private var schedule: [(at: Timestamp, seq: Int, item: Item)] = []
    private var seq = 0
    /// Tool deaths, logouts and power cuts are rare in a calm run, so that long stretches of
    /// ordinary operation are exercised as well.
    private var calm = false
    private var resting = false

    // What the checker remembers.
    private var ops: [Op] = []
    private var kindOfNextLaunch: [Int: OpKind] = [:]
    private var promises: [BundleID: Promise] = [:]
    private var endedPromises: [Int: (how: AppReport.Kind, promise: Promise)] = [:]
    /// Promises that ended without a report of their own.
    private var droppedInFlight: [Int: Promise] = [:]
    private var nextSerial = 1
    private var evaluated: Set<ProcKey> = []
    private var autoStarts: [BundleID: [Timestamp]] = [:]
    private var lastPowerOff: Timestamp?
    private var userActedSincePowerOff = true
    private var shuttingDown = false
    private var firstStep = true
    /// Processes the tool took for its own although they were not, where it had no way of knowing.
    private var mistaken: Set<ProcKey> = []
    /// Products of a reopen from an earlier run that the repeated reopen landed on and that the
    /// planner did not take for its own.
    private var disowned: Set<ProcKey> = []
    /// Processes that were counted once as claimed on the word of a launch the tool had lost track of.
    private var lostTrack: Set<ProcKey> = []

    // Results.
    private(set) var violations: [(rule: String, detail: String)] = []
    private(set) var steps = 0
    private(set) var counters: [String: Int] = [:]
    var tracing = false
    private(set) var trace: [String] = []

    init(seed: UInt64, knobs: Knobs = Knobs()) {
        self.seed = seed
        self.knobs = knobs
        rng = ChaosRandom(seed: seed)
        let now = ChaosRun.epoch
        world = World(now: now, systemZone: "Asia/Shanghai", loginTime: now - 3600, toolStart: now, osBuild: "26A1")
        config.timing = knobs.timing
        for b in ChaosRun.apps {
            config.rules[b] = Rule(mode: .follow, enforce: rng.chance(0.7) ? .auto : .ask)
            world.appPaths[b] = Sim.path(b)
            world.appVersions[b] = "1.0"
        }
        if rng.chance(0.5) { unreadable.insert(Sim.word) }
        if rng.chance(0.5) { unreadable.insert(Sim.firefox) }
        if rng.chance(0.4) { unreadable.insert(Sim.chrome) }
        if rng.chance(0.3) { unreadable.insert(Sim.probe) }
        if rng.chance(0.3) { world.loginTime = now - rng.uniform(1, knobs.timing.loginGrace - 1) }
        if rng.chance(0.2) { world.autoNeedsLocalProof = true }
        mergeOnCompletion = rng.chance(0.6)
        calm = rng.chance(0.5)
    }

    // MARK: Bookkeeping helpers

    private var t: Timing { config.timing }

    private func count(_ what: String) { counters[what, default: 0] += 1 }

    private func fail(_ rule: String, _ detail: @autoclosure () -> String) {
        if ChaosRun.pendingRules[rule] != nil && !knobs.pending { return }
        if violations.contains(where: { $0.rule == rule }) { return }
        violations.append((rule, detail()))
    }

    private func note(_ line: @autoclosure () -> String) {
        guard tracing else { return }
        trace.append(String(format: "%9.3f ", world.now - ChaosRun.epoch) + line())
    }

    private func body(_ key: ProcKey) -> Body? { bodies.first { $0.proc.key == key } }

    private func visibleInstances(_ b: BundleID) -> [Proc] { world.procs.filter { $0.bundleID == b } }

    private func refreshWorld() { world.procs = bodies.filter(\.visible).map(\.proc) }

    private func at(_ delay: Double, _ item: Item) {
        seq += 1
        schedule.append((world.now + delay, seq, item))
    }

    // MARK: The machine

    @discardableResult
    private func spawn(_ b: BundleID, tz: String?, parentIsLaunchd: Bool?, args: [String]?, start: Timestamp,
                       op: Int?, visible: Bool) -> ProcKey {
        let key = ProcKey(pid: nextPID, start: start)
        nextPID += 1
        let env: EnvRead = unreadable.contains(b) ? .unreadable : .readable(tz: tz, hasTZFILE: false)
        let proc = Proc(key: key, bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: parentIsLaunchd, extraArgs: args, env: env)
        bodies.append(Body(proc: proc, tz: tz, op: op, visible: visible))
        return key
    }

    private func remove(_ key: ProcKey) -> Body? {
        guard let index = bodies.firstIndex(where: { $0.proc.key == key }) else { return nil }
        return bodies.remove(at: index)
    }

    /// Whether LaunchServices still has an open for this app in hand. Until it is done with it,
    /// another start of the same app joins that launch instead of making a process of its own.
    private func openInHand(_ b: BundleID) -> Bool {
        schedule.contains { if case .open(let index) = $0.item { return ops[index].request.bundleID == b } else { return false } }
    }

    private func process(_ item: Item) {
        switch item {
        case .exit(let key):
            guard let gone = remove(key) else { return }
            let b = gone.proc.bundleID
            note("  machine: \(key) of \(b) exits")
            if respawns.contains(b), !openInHand(b) {
                spawn(b, tz: nil, parentIsLaunchd: true, args: [], start: world.now, op: nil, visible: true)
            }
            send(.procsChanged)

        case .open(let index):
            let request = ops[index].request
            let b = request.bundleID
            let running = bodies.filter { $0.proc.bundleID == b }
            if !request.newInstance, !running.isEmpty {
                // LaunchServices hands the open to an instance that is already there.
                let landed = rng.pick(running).proc.key
                note("  machine: launch \(index) lands on \(landed)")
                at(rng.uniform(0, 0.5), .completion(index, LaunchOutcome(key: landed)))
            } else {
                let hidden = knobs.listLag && rng.chance(0.4)
                let key = spawn(b, tz: request.environment["TZ"], parentIsLaunchd: true, args: request.arguments,
                                start: world.now, op: index, visible: !hidden)
                ops[index].product = key
                note("  machine: launch \(index) creates \(key)\(hidden ? " (not listed yet)" : "")")
                at(rng.uniform(0, 1.2), .completion(index, LaunchOutcome(key: key)))
                if hidden { at(rng.uniform(0.05, 2.5), .listed(key)) } else { send(.procsChanged) }
            }

        case .completion(let index, let outcome):
            let op = ops[index]
            // A callback belongs to the process that asked; after a death of the tool nobody hears it.
            guard alive, op.incarnation == incarnation else { return }
            if mergeOnCompletion, let key = outcome.key, let i = bodies.firstIndex(where: { $0.proc.key == key }) {
                bodies[i].visible = true
            }
            send(.launchCompleted(bundleID: op.request.bundleID, opID: op.id, outcome: outcome))

        case .listed(let key):
            guard let i = bodies.firstIndex(where: { $0.proc.key == key }), !bodies[i].visible else { return }
            bodies[i].visible = true
            send(.procsChanged)
        }
    }

    /// Moves the clock, letting everything that is due happen on the way.
    private func advance(_ seconds: Double) {
        let end = world.now + seconds
        while true {
            let item = schedule.min { ($0.at, $0.seq) < ($1.at, $1.seq) }
            var next = end
            var what = 0
            if alive, let w = wake, w <= next { next = w; what = 1 }
            if let item = item, item.at <= next { next = item.at; what = 2 }
            world.now = max(world.now, next)
            if what == 0 { return }
            if what == 2, let item = item {
                schedule.removeAll { $0.seq == item.seq }
                process(item.item)
            } else {
                wake = nil
                // A timer fires at its time or a little after it.
                if rng.chance(0.3) { world.now += rng.uniform(0, 0.05) }
                send(.tick)
            }
        }
    }

    // MARK: The tool

    private func send(_ event: Event) {
        guard alive else { return }
        inbox.append(event)
        guard !stepping else { return }
        stepping = true
        defer { stepping = false }
        while alive, !inbox.isEmpty {
            let next = inbox.removeFirst()
            refreshWorld()
            let before = state
            let actions = Planner.step(&state, config: config, world: world, event: next)
            steps += 1
            note("\(describe(next)) -> \(actions.map(describe).joined(separator: ", "))")
            check(before, next, actions)
            carryOut(actions)
        }
        inbox.removeAll()
    }

    private func carryOut(_ actions: [Action]) {
        // The tool can die between saving its state and doing what the step asked for.
        var cut: Int?
        let effects = actions.indices.filter {
            switch actions[$0] {
            case .terminate, .launch: return true
            default: return false
            }
        }
        if knobs.midStepCrashes, !resting, let firstEffect = effects.first, rng.chance(calm ? 0.004 : 0.02) {
            cut = firstEffect + rng.below(effects.count)
        }
        for (index, action) in actions.enumerated() {
            if let cut = cut, index >= cut {
                note("  the tool dies in the middle of the step")
                count("death in the middle of a step")
                die()
                pendingBoot = world.now + rng.uniform(0.5, 0.8 * t.crashIntentGrace)
                return
            }
            switch action {
            case .persist:
                disk = state.persisted
            case .terminate(let key):
                guard let target = body(key) else { continue }
                let b = target.proc.bundleID
                if refuses.contains(b) {
                    if rng.chance(0.5) { inbox.append(.terminateRefused(key)) }
                } else if rng.chance(0.1) {
                    at(rng.uniform(t.quitTimeout + 1, 2 * t.quitTimeout), .exit(key))
                } else {
                    at(rng.uniform(0.1, min(4, 0.6 * t.quitTimeout)), .exit(key))
                }
            case .launch(let request):
                let kind = kindOfNextLaunch[request.opID] ?? .user
                let pre = Set(visibleInstances(request.bundleID).map(\.key.pid))
                ops.append(Op(incarnation: incarnation, id: request.opID, request: request, issuedAt: world.now, pre: pre,
                              kind: kind, product: nil))
                let index = ops.count - 1
                if case .reopen = kind {
                    if let handed = promises[request.bundleID]?.handedOver {
                        ops[index].repeats = handed.since
                        ops[index].repeatsZone = handed.tz
                    } else if let earlier = promises[request.bundleID]?.reopenOp, ops[earlier].carried {
                        ops[index].repeats = ops[earlier].issuedAt
                        ops[index].repeatsZone = ops[earlier].request.environment["TZ"]
                    }
                    promises[request.bundleID]?.reopenOp = index
                }
                if knobs.launchFailures, rng.chance(0.08) {
                    count("launch that fails")
                    at(rng.uniform(0.05, 0.5), .completion(index, LaunchOutcome(key: nil, error: "cannot be opened")))
                } else if knobs.stalls, rng.chance(0.08) {
                    count("launch that stalls")
                    let later = rng.uniform(t.launchTimeout + 1, 1.5 * t.intentExpiry)
                    switch rng.below(4) {
                    case 0: break                                                       // never heard of again
                    case 1: at(later, .completion(index, LaunchOutcome(key: nil, error: "cancelled")))
                    default: at(later, .open(index))
                    }
                } else {
                    at(rng.uniform(0.02, 1.5), .open(index))
                }
            case .wake(let time):
                wake = time
            case .askAboutIntent(let b):
                asks.append(b)
            case .requestExitCheck(let b):
                inbox.append(.exitChecked(bundleID: b, confirmed: false))
            case .report, .log:
                break
            }
        }
    }

    private func die() {
        alive = false
        wake = nil
        inbox.removeAll()
        asks.removeAll()
    }

    private func boot() {
        guard !alive else { return }
        // What was saved is all the new run has, and it has to survive being written and read.
        if let data = try? StateCoding.encode(disk), let read = try? StateCoding.decode(PersistedState.self, from: data), read == disk {
            disk = read
        } else {
            fail("what-is-saved-can-be-read-back", "seed \(seed)")
        }
        guard let restored = EngineState(persisted: disk) else { return }
        pendingBoot = nil
        state = restored
        incarnation += 1
        alive = true
        world.toolStart = world.now
        firstStep = true
        evaluated = []
        lastPowerOff = nil
        userActedSincePowerOff = true
        shuttingDown = false
        kindOfNextLaunch = [:]
        // The checker's notion of the promises follows what is on disk. A restart that is picked
        // up again is no longer a clean one, and nobody waits for its addresses any more.
        for b in ChaosRun.apps {
            guard let intent = disk.intents[b] else { promises[b] = nil; continue }
            promises[b]?.clean = false
            promises[b]?.urls = []
            promises[b]?.handedOver = nil
            if case .launching(let since, let tz) = intent.phase {
                if let index = promises[b]?.reopenOp { ops[index].carried = true }
                if world.loginTime.map({ $0 <= since }) ?? true { promises[b]?.handedOver = (since, tz) }
            }
        }
        note("the tool starts (the previous run \(disk.cleanShutdown ? "shut down cleanly" : "did not shut down cleanly"))")
        send(.toolStarted(afterCrash: !disk.cleanShutdown))
    }

    /// Lets time pass while the tool is not running, then starts it.
    private func downtime(_ seconds: Double) {
        advance(seconds)
        boot()
    }

    // MARK: The rules

    private func check(_ before: EngineState, _ event: Event, _ actions: [Action]) {
        let now = world.now
        let t = config.timing
        let eps = 1e-6
        let procs = world.procs
        let aliveKeys = Set(procs.map(\.key))
        let reports: [AppReport] = actions.compactMap { if case .report(let r) = $0 { return r } else { return nil } }
        let launches: [LaunchRequest] = actions.compactMap { if case .launch(let r) = $0 { return r } else { return nil } }
        let terminates: [ProcKey] = actions.compactMap { if case .terminate(let k) = $0 { return k } else { return nil } }
        func kinds(_ b: BundleID) -> [AppReport.Kind] { reports.filter { $0.bundleID == b }.map(\.kind) }
        func context() -> String { "seed \(seed), t+\(String(format: "%.3f", now - ChaosRun.epoch)), event \(describe(event))" }
        /// Whether the planner may rely on this process running with that zone: by what it
        /// takes the process to run with, and not at all for a process that two launches with
        /// different zones ended in and that does not show which it was.
        func inZone(_ p: Proc, _ zone: ZoneID, _ known: EngineState) -> Bool {
            if known.contested.contains(p.key), p.env == .unreadable { return false }
            return Planner.same(Planner.actual(p, known, config, world), zone)
        }
        /// The app whose overdue launch completes in this step while a newer launch of it is
        /// with the system. Nobody waits for the overdue one: what becomes of it is recorded
        /// and not reported, because the report would be taken for the answer to the newer request.
        var overtaken: BundleID?
        if case .launchCompleted(let about, let id, _) = event, let late = before.lateLaunches[id], late.bundleID == about,
           before.pendingLaunches[about] != nil {
            overtaken = about
        }
        func proof(_ b: BundleID) -> String { "\(b)|\(world.osBuild)" }
        var starting = false
        var afterCrash = false
        if case .toolStarted(let crashed) = event { starting = true; afterCrash = crashed }
        var isPowerOff = false
        if case .powerOff = event { isPowerOff = true }
        switch event {
        case .userRelaunch, .userLaunch, .userResolveIntent, .userCancelRelaunch, .userResume: userActedSincePowerOff = true
        default: break
        }
        // The planner clears its count of repairs before it counts one started in this same step.
        if case .userResume(let b) = event { autoStarts[b] = [] }

        // --- Saving. Whatever is to survive a death of the tool is on disk before anything else is done.
        let changed = before.persisted != state.persisted
        let persists = actions.indices.filter { actions[$0] == .persist }
        if changed, persists != [0] { fail("persist-comes-first", context()) }
        if !changed, !persists.isEmpty { fail("persist-only-when-something-changed", context()) }

        // --- The clean-shutdown flag is true from a power-off to the exit and at no other time,
        // and never while a promise is pending.
        if state.cleanShutdown != isPowerOff { fail("clean-shutdown-flag", context()) }
        if state.cleanShutdown, !state.intents.isEmpty { fail("clean-shutdown-flag-with-a-promise", context()) }

        // --- Wake-ups: exactly one, in the future, no later than the watchdog period, and no later
        // than any deadline the engine depends on.
        let wakes: [Timestamp] = actions.compactMap { if case .wake(let time) = $0 { return time } else { return nil } }
        if wakes.count != 1 { fail("one-wake-per-step", "\(wakes) \(context())") }
        let wakeAt = wakes.first ?? .infinity
        if wakeAt <= now { fail("wake-in-the-future", context()) }
        if wakeAt > now + t.observeInterval + eps { fail("wake-within-the-watchdog-period", context()) }
        /// Whether the time `limit` after `since` has come. Said the way the wake-ups are computed.
        func reached(_ since: Timestamp, _ limit: Double) -> Bool { now >= since + limit }
        /// Clearly before that time: an action that comes now comes early.
        func early(_ since: Timestamp, _ limit: Double) -> Bool { now < since + limit - eps }
        func covered(_ deadline: Timestamp, _ what: String) {
            if deadline > now, wakeAt > deadline + eps { fail("wake-covers-every-deadline", "\(what) \(context())") }
        }

        // --- No deadline has been slept through, nothing is kept for ever. A deadline counts as
        // reached at the very time the planner asks to be woken for it.
        let suspended = Planner.isSuspended(state, world)
        for b in state.intents.keys.sorted() {
            guard let intent = state.intents[b] else { continue }
            let victimsAlive = intent.victims.contains { aliveKeys.contains($0) }
            switch intent.phase {
            case .terminating(let since):
                if !victimsAlive { fail("terminating-means-a-victim-still-runs", "\(b) \(context())") }
                if reached(since, t.quitTimeout) { fail("quit-timeout-is-acted-on", "\(b) \(context())") }
                covered(since + t.quitTimeout, "quit timeout of \(b)")
            case .waitingQuit:
                if !victimsAlive { fail("waiting-means-a-victim-still-runs", "\(b) \(context())") }
                if reached(intent.createdAt, t.intentExpiry) { fail("expiry-is-acted-on", "\(b) waiting \(context())") }
                covered(intent.createdAt + t.intentExpiry, "expiry of \(b)")
            case .reopening(let due):
                if due <= now, !suspended { fail("reopen-happens-when-due", "\(b) \(context())") }
                covered(due, "reopen of \(b)")
                if due <= now, let until = state.suspendedUntil { covered(until, "end of the logout window") }
            case .launching(let since, _):
                if reached(since, t.intentExpiry) { fail("expiry-is-acted-on", "\(b) launching \(context())") }
                covered(since + t.intentExpiry, "lapse of the reopen of \(b)")
                let live = state.pendingLaunches[b].map { $0.openedAt == since } ?? false
                let late = state.lateLaunches.values.contains { $0.bundleID == b && $0.pending.openedAt == since }
                if !live, !late { fail("launching-means-a-launch-is-outstanding", "\(b) \(context())") }
            case .awaitingUser:
                if reached(intent.createdAt, t.intentExpiry) { fail("expiry-is-acted-on", "\(b) question \(context())") }
                covered(intent.createdAt + t.intentExpiry, "expiry of the question about \(b)")
                if procs.contains(where: { $0.bundleID == b && !Planner.isForeign($0, state) }) {
                    fail("no-question-while-the-app-runs", "\(b) \(context())")
                }
            }
        }
        for (b, pending) in state.pendingLaunches {
            if reached(pending.openedAt, t.launchTimeout) { fail("launch-timeout-is-acted-on", "\(b) \(context())") }
            covered(pending.openedAt + t.launchTimeout, "launch timeout of \(b)")
        }
        for late in state.lateLaunches.values where !early(late.pending.openedAt, t.intentExpiry + 2 * eps) {
            fail("overdue-launches-do-not-leak", "\(late.bundleID) \(context())")
        }
        for (key, entry) in state.ledger where !aliveKeys.contains(key) && !early(entry.launchedAt, t.ledgerGrace + 2 * eps) {
            fail("ledger-entries-of-dead-processes-do-not-leak", "\(key) \(context())")
        }
        if let until = state.suspendedUntil {
            if until <= now { fail("the-logout-window-ends", context()) }
            covered(until, "end of the logout window")
        }

        // --- Who is asked to quit. Only the victims of a promise that is on disk: as its first act,
        // and again while a request has had no effect. Only instances in the wrong zone, never an
        // external instance.
        var repeated: Set<BundleID> = []
        for key in terminates {
            guard let p = procs.first(where: { $0.key == key }) else {
                fail("quit-only-what-runs", "\(key) \(context())")
                continue
            }
            let b = p.bundleID
            guard let intent = state.intents[b], intent.victims.contains(key), case .terminating(let since) = intent.phase else {
                fail("quit-only-for-a-saved-promise", "\(key) \(context())")
                continue
            }
            if let old = before.intents[b], old.victims.contains(key) {
                // A repeat: the same graceful request, after 3 s and again halfway through the quit
                // timeout, while the instance is still there. Nothing once the timeout has passed.
                repeated.insert(b)
                let due = [min(3, t.quitTimeout / 4), t.quitTimeout / 2]
                let asks = promises[b]?.asks ?? 1
                if asks > due.count || early(since, due[min(asks, due.count) - 1]) || reached(since, t.quitTimeout) {
                    fail("a-quit-request-is-repeated-twice-at-its-times", "\(key) asks \(asks) \(context())")
                }
                continue
            }
            if intent.createdAt != now || since != now {
                fail("quit-only-for-a-saved-promise", "\(key) \(context())")
                continue
            }
            if inZone(p, Planner.want(b, before, config, world), before) {
                fail("never-quit-an-instance-in-the-right-zone", "\(key) \(context())")
            }
            if Planner.isForeign(p, before), visibleInstances(b).count > 1 {
                fail("never-quit-an-external-instance", "\(key) \(context())")
            }
        }
        for b in repeated {
            // A repeat goes to every victim that is still there, once.
            let again = terminates.filter { key in procs.contains { $0.key == key && $0.bundleID == b } }
            let still = (state.intents[b]?.victims ?? []).filter { aliveKeys.contains($0) }
            if again.count != still.count || Set(again) != Set(still) { fail("a-repeat-goes-to-every-victim-still-running", "\(b) \(context())") }
            promises[b]?.asks += 1
        }
        for b in state.intents.keys.sorted() {
            // And a repeat that is due is sent.
            guard let intent = state.intents[b], case .terminating(let since) = intent.phase, let asks = promises[b]?.asks else { continue }
            let due = [min(3, t.quitTimeout / 4), t.quitTimeout / 2]
            if asks <= due.count {
                if reached(since, due[asks - 1]), !starting { fail("a-quit-request-without-effect-is-repeated", "\(b) \(context())") }
                covered(since + due[asks - 1], "repeat of the quit request to \(b)")
            }
        }
        let fresh = terminates.filter { key in !repeated.contains(procs.first { $0.key == key }?.bundleID ?? "") }
        if !fresh.isEmpty {
            switch event {
            case .configChanged, .carrierChanged, .syncCommitted, .verification, .userResume, .userCancelRelaunch,
                 .userResolveIntent, .powerOff, .beginShutdown, .terminateRefused, .userPauseWarm, .exitChecked, .userLaunch:
                // None of these is "a new process appeared" or a request to restart. Only a process
                // that nobody had looked at yet can be picked up in the same step.
                for key in fresh where evaluated.contains(key) {
                    fail("only-a-new-process-or-a-request-starts-a-quit", "\(key) \(context())")
                }
            default:
                break
            }
        }

        // A repeated reopen that did not take the process it was handed to has disowned it. That
        // is noted before the promises are judged: a repair of that process that starts in this
        // very step is judged with it.
        if case .launchCompleted(let about, let id, let outcome) = event, let key = outcome.key,
           let op = ops.last(where: { $0.incarnation == incarnation && $0.id == id }), let earlier = op.repeats,
           !op.pre.contains(key.pid), key.start >= earlier - 1,
           reports.contains(where: { $0.bundleID == about && ($0.kind == .delivered || $0.kind == .misdelivered) }) {
            disowned.insert(key)
        }

        // --- Promises, one app at a time. Within one step a promise can end and the next one begin
        // (the app came back by itself and is repaired at once), so the two are told apart first.
        var replaced: Set<BundleID> = []
        for b in ChaosRun.apps {
            let was = before.intents[b]
            let becomes = state.intents[b]
            let said = kinds(b)
            let terminal = said.filter {
                switch $0 {
                case .launched, .delivered, .misdelivered, .abandoned: return true
                default: return false
                }
            }
            let launchedNow = launches.contains { $0.bundleID == b }
            let ownInstanceRuns = procs.contains { $0.bundleID == b && !Planner.isForeign($0, state) }
            let provenNow = state.autoProven.contains(proof(b)) && !before.autoProven.contains(proof(b))

            var ended = was
            var began = becomes
            var continued: (old: Intent, new: Intent)?
            if let old = was, let new = becomes {
                var fresh = false
                if case .terminating(let since) = new.phase, since == now, new.createdAt == now, new.victims != old.victims {
                    fresh = true
                }
                if fresh {
                    replaced.insert(b)
                } else {
                    ended = nil
                    began = nil
                    continued = (old, new)
                }
            } else if was == nil {
                ended = nil
            } else {
                began = nil
            }

            // A promise ends.
            if let old = ended {
                let promise = promises[b]
                // What a completion says ends a promise only while its reopen is in flight; said
                // in any other phase it is about another launch of the same app.
                var terminal = terminal
                if case .launching = old.phase {} else {
                    terminal = terminal.filter { if case .abandoned = $0 { return true } else { return false } }
                }
                if starting {
                    checkPromiseEndedAtStart(b, old, afterCrash, ownInstanceRuns, aliveKeys, context())
                } else if isPowerOff {
                    // A reopen that is already with the system is not given up: it reports for
                    // itself when it completes (an overdue one has been reported as stalled).
                    var inFlight = false
                    if case .launching = old.phase { inFlight = true }
                    if inFlight ? !terminal.isEmpty : terminal != [.abandoned(.powerOff)] {
                        fail("a-power-off-reports-what-it-drops", "\(b) \(said) \(context())")
                    }
                } else if case .userLaunch(let asked, _, _, _) = event, asked == b, old.phase == .awaitingUser, terminal.isEmpty {
                    // Starting the app is an answer to the question; the launch itself is the report.
                } else if takesOver(event, b, old, before), terminal.isEmpty {
                    // A reopen that is overdue has been reported as stalled; a new request for the
                    // app takes its place and is answered for itself.
                } else if terminal.count != 1 {
                    if promise?.confused != true { fail("a-promise-ends-with-exactly-one-report", "\(b) \(said) \(context())") }
                } else {
                    checkPromiseEnd(b, old, terminal[0], event, ownInstanceRuns, aliveKeys, isOverdue(b, old, before), context())
                }
                if let promise = promise {
                    if let how = terminal.first { endedPromises[promise.serial] = (how, promise) } else { droppedInFlight[promise.serial] = promise }
                }
                promises[b] = nil
            }

            // One clean restart that the user asked for is what allows automatic repair on a
            // system that continuous integration has not covered; nothing else does.
            if case .launchCompleted(let about, let id, let outcome) = event, about == b,
               let op = ops.last(where: { $0.incarnation == incarnation && $0.id == id }), case .reopen(let serial) = op.kind,
               let key = outcome.key, !op.pre.contains(key.pid), key.start >= (op.repeats.map { $0 - 1 } ?? op.issuedAt),
               said.contains(.launched) || (overtaken == b && state.ledger[key] != nil && before.ledger[key] == nil),
               let promise = endedPromises[serial]?.promise ?? droppedInFlight[serial], promise.manual, promise.clean {
                if !state.autoProven.contains(proof(b)) { fail("a-clean-manual-restart-is-proof", "\(b) \(context())") }
            } else if provenNow {
                fail("proof-only-from-a-clean-manual-restart", "\(b) \(context())")
            }

            // A promise begins.
            if let intent = began {
                var promise = Promise(serial: nextSerial, manual: intent.source == .manual)
                nextSerial += 1
                count(intent.source == .auto ? "automatic repair" : "manual restart")
                if let pending = before.pendingLaunches[b], pending.openedAt + t.launchTimeout > now {
                    // Unless that launch completes in this very step.
                    if case .launchCompleted(let about, let id, _) = event, about == b, id == pending.opID {} else {
                        fail("no-quit-while-a-launch-is-in-flight", "\(b) \(context())")
                    }
                }
                switch intent.source {
                case .manual:
                    if case .userRelaunch(let asked, let urls) = event, asked == b {
                        promise.urls = urls
                    } else {
                        fail("a-manual-restart-needs-a-request", "\(b) \(context())")
                    }
                    let wanted = Planner.want(b, before, config, world)
                    let wrong = procs.filter {
                        $0.bundleID == b && !inZone($0, wanted, before)
                            && !(Planner.isForeign($0, before) && visibleInstances(b).count > 1)
                    }
                    if Set(wrong.map(\.key)) != Set(intent.victims) {
                        fail("a-manual-restart-takes-every-own-instance-in-the-wrong-zone", "\(b) \(context())")
                    }
                case .auto:
                    checkAutomaticRepair(b, intent, before, context())
                }
                let asked = terminates.filter { key in procs.contains { $0.key == key && $0.bundleID == b } }
                if asked.isEmpty || asked.count != intent.victims.count || Set(asked) != Set(intent.victims) {
                    fail("every-victim-is-asked-to-quit-when-the-promise-begins", "\(b) \(context())")
                }
                promises[b] = promise
            }
            if starting, becomes != nil, promises[b] == nil {
                promises[b] = Promise(serial: nextSerial, manual: becomes?.source == .manual, clean: false)
                nextSerial += 1
            }

            // A promise changes phase.
            if let (old, new) = continued, old.phase != new.phase, !starting {
                switch (old.phase, new.phase) {
                case (.terminating(let since), .waitingQuit):
                    if early(since, t.quitTimeout) { fail("waiting-only-after-the-quit-timeout", "\(b) \(context())") }
                    if !said.contains(.waitingForQuit) { fail("waiting-is-reported", "\(b) \(context())") }
                    if !new.urls.isEmpty { fail("addresses-are-dropped-when-the-quit-times-out", "\(b) \(context())") }
                    // A quit that did not work takes automatic repair away from the app.
                    if !state.autoDemoted.contains(proof(b)) || state.autoProven.contains(proof(b)) {
                        fail("a-quit-that-fails-demotes-the-app", "\(b) \(context())")
                    }
                    promises[b]?.clean = false
                    promises[b]?.urls = []
                case (.terminating, .reopening(let due)), (.waitingQuit, .reopening(let due)):
                    if old.victims.contains(where: { aliveKeys.contains($0) }) { fail("reopen-only-after-every-victim-is-gone", "\(b) \(context())") }
                    if due < now + t.reopenDelay - eps { fail("reopen-waits-for-the-delay", "\(b) \(context())") }
                case (.reopening(let due), .launching):
                    if now < due { fail("reopen-waits-for-the-delay", "\(b) \(context())") }
                    if !launchedNow { fail("launching-means-a-launch-was-issued", "\(b) \(context())") }
                case (.launching, .awaitingUser):
                    let failed = said.contains { if case .launchFailed = $0 { return true } else { return false } }
                    if !failed || !actions.contains(.askAboutIntent(b)) { fail("a-failed-reopen-is-said-and-asked-about", "\(b) \(context())") }
                    if case .launchCompleted(_, let id, _) = event, let op = ops.last(where: { $0.incarnation == incarnation && $0.id == id }),
                       let serial = promises[b]?.serial, op.kind != .reopen(serial) {
                        // It was another launch that failed; the reopen itself is still on its way.
                        fail("completion-of-another-launch-ends-the-promise", "\(b) \(context())")
                        promises[b]?.confused = true
                    } else {
                        promises[b]?.clean = false
                        promises[b]?.urls = []
                        // The system has been seen to go through with a launch it answered
                        // "failed": the planner keeps it as a hand-over.
                        if case .launching(let since, let tz) = old.phase { promises[b]?.handedOver = (since, tz) }
                    }
                case (.awaitingUser, .launching), (.awaitingUser, .reopening):
                    switch event {
                    case .userRelaunch(let asked, _) where asked == b: break
                    case .userResolveIntent(let asked, true) where asked == b: break
                    default: fail("a-question-is-answered-only-by-the-user", "\(b) \(context())")
                    }
                case (.terminating, .terminating), (.launching, .launching), (.reopening, .reopening):
                    fail("phases-do-not-restart", "\(b) \(old.phase) -> \(new.phase) \(context())")
                default:
                    fail("phases-follow-the-design", "\(b) \(old.phase) -> \(new.phase) \(context())")
                }
            }
            if starting, becomes?.phase == .awaitingUser, !actions.contains(.askAboutIntent(b)) {
                fail("a-promise-that-cannot-continue-is-asked-about", "\(b) \(context())")
            }
        }
        if case .terminateRefused(let key) = event, let p = procs.first(where: { $0.key == key }) {
            let b = p.bundleID
            if (promises[b]?.asks ?? 1) > 1 {
                // The answer to a repeated request. The system gives it when the app is already on
                // its way out, so it is no refusal: nothing is taken away and the restart stays as
                // clean as it was. Only the answer to the first request says whether the app could be asked.
                if state.autoDemoted != before.autoDemoted || state.autoProven != before.autoProven {
                    fail("a-repeat-that-was-not-sent-is-no-refusal", "\(b) \(context())")
                }
            } else {
                if !state.autoDemoted.contains(proof(b)) || state.autoProven.contains(proof(b)) {
                    fail("a-quit-that-fails-demotes-the-app", "\(b) \(context())")
                }
                if state.intents[b]?.victims.contains(key) == true { promises[b]?.clean = false }
            }
        }

        // --- Launches: never on top of one in flight, with the environment the rules ask for, and
        // a reopen only when the app is not running.
        for request in launches {
            let b = request.bundleID
            if let pending = before.pendingLaunches[b], pending.openedAt + t.launchTimeout > now {
                fail("one-launch-in-flight-per-app", "\(b) \(context())")
            }
            let wanted = Planner.want(b, before, config, world)
            let expected: [String: String] = Planner.same(wanted, Planner.carrierZone(config, world)) ? [:] : ["TZ": wanted, "__XPC_TZ": wanted]
            if request.environment != expected { fail("a-launch-carries-the-wanted-zone", "\(b) \(request.environment) \(context())") }
            var kind = OpKind.user
            if case .launching? = state.intents[b]?.phase, let promise = promises[b] {
                kind = .reopen(promise.serial)
                let running = visibleInstances(b)
                if running.contains(where: { !Planner.isForeign($0, before) }) { fail("no-reopen-next-to-a-running-instance", "\(b) \(context())") }
                if !running.isEmpty, !request.newInstance { fail("reopen-absorbed-by-a-foreign-instance", "\(b) \(context())") }
                if let last = lastPowerOff, now - last < t.powerOffResume, !userActedSincePowerOff {
                    fail("no-reopen-while-a-logout-may-be-in-progress", "\(b) \(context())")
                }
                if AppFamily.of(b) == .chromium, !request.arguments.contains(Planner.restoreSessionFlag) {
                    fail("a-chromium-reopen-restores-the-session", "\(b) \(context())")
                }
                var answering = false
                if case .userRelaunch(let asked, _) = event, asked == b, before.intents[b]?.phase == .awaitingUser { answering = true }
                // The addresses of a restart that answers a question are looked at with the request below.
                if !answering, request.urls != promise.urls {
                    fail("addresses-go-with-the-restart-they-were-given-to", "\(b) \(request.urls) \(context())")
                }
            } else if case .userLaunch(let asked, _, let urls, _) = event, asked == b {
                kind = .user
                if request.urls != urls { fail("addresses-go-with-the-start-they-were-given-to", "\(b) \(context())") }
                // A start that takes the place of a reopen the tool still owes, with no instance
                // of the tool's or the user's running, brings back what the tool quit: it is
                // issued the way the reopen is. Any other start is a plain one.
                let standsIn = Planner.hasOverdueReopen(b, before) && !procs.contains { $0.bundleID == b && !Planner.isForeign($0, before) }
                if AppFamily.of(b) == .chromium, request.arguments.contains(Planner.restoreSessionFlag) != standsIn {
                    fail(standsIn ? "a-start-in-place-of-a-reopen-restores-the-session" : "a-plain-start-does-not-restore-a-session", "\(b) \(context())")
                }
            } else {
                fail("a-launch-has-a-cause", "\(b) \(context())")
            }
            kindOfNextLaunch[request.opID] = kind
        }

        // --- Reports: each has a cause, and each cause has its report.
        for report in reports {
            let b = report.bundleID
            switch report.kind {
            case .launched, .delivered, .misdelivered, .launchFailed:
                guard case .launchCompleted(let about, let id, let outcome) = event, about == b,
                      let op = ops.last(where: { $0.incarnation == incarnation && $0.id == id }) else {
                    fail("a-report-has-a-cause", "\(report) \(context())")
                    continue
                }
                var expected: [AppReport.Kind]
                if let key = outcome.key {
                    expected = [(!op.pre.contains(key.pid) && key.start >= op.issuedAt) ? .launched : .delivered]
                    // Where another launch of the tool has a claim on the same process (it is in the
                    // ledger already, or that launch is still outstanding), no new instance need be claimed.
                    let rivals = ops.filter { $0.incarnation == incarnation && $0.id != id && $0.request.bundleID == b
                        && !$0.pre.contains(key.pid) && key.start >= $0.issuedAt }
                    if before.ledger[key] != nil || !rivals.isEmpty { expected.append(.delivered) }
                    // The product of the hand-over that this reopen repeats may be taken for what it is.
                    if let earlier = op.repeats, !op.pre.contains(key.pid), key.start >= earlier - 1 {
                        expected.append(.launched)
                        // Where the hand-over passed another zone than its repeat, a process that
                        // started after the repeat can be the work of either. What it shows of its
                        // environment decides: the repeat's zone, or the hand-over's on an ordinary
                        // start. Where it shows neither, or nothing, nothing need be claimed.
                        let own = op.request.environment["TZ"]
                        if key.start >= op.issuedAt, op.repeatsZone != own, !op.request.newInstance {
                            var tells = false
                            if let seen = procs.first(where: { $0.key == key }), case .readable(let has, _) = seen.env {
                                tells = has == own || (has == op.repeatsZone && Planner.isOrdinaryStart(seen))
                            }
                            if !tells {
                                expected.append(.delivered)
                                count("repeated reopen whose process does not show which of two zones it was started with")
                            }
                        }
                        if report.kind != .launched { disowned.insert(key) }
                    }
                } else {
                    expected = [.launchFailed(outcome.error ?? "no application was returned")]
                }
                if expected.contains(.delivered), let key = outcome.key {
                    // Which instance takes an open is the system's choice; one in another zone is named as such.
                    let wanted = Planner.want(b, state, config, world)
                    let right = procs.first { $0.key == key }.map { inZone($0, wanted, state) }
                        ?? Planner.same(wanted, Planner.carrierZone(config, world))
                    expected = expected.map { $0 == .delivered ? (right ? .delivered : .misdelivered) : $0 }
                }
                if !expected.contains(report.kind) { fail("a-completion-is-reported-as-what-it-was", "\(report) expected \(expected) \(context())") }
                if case .reopen(let serial) = op.kind, endedPromises[serial]?.how == .abandoned(.powerOff), report.kind == .launched {
                    fail("abandoned-at-a-power-off-and-then-launched", "\(b) \(context())")
                }
            case .launchStalled:
                if let pending = before.pendingLaunches[b], !early(pending.openedAt, t.launchTimeout) {} else {
                    fail("a-report-has-a-cause", "\(report) \(context())")
                }
            case .launchIgnored(let why):
                switch event {
                case .userLaunch(let asked, _, _, _) where asked == b: break
                case .userRelaunch(let asked, _) where asked == b: break
                case .userCancelRelaunch(let asked) where asked == b: break
                case .userResolveIntent(let asked, _) where asked == b: break
                default: fail("a-report-has-a-cause", "\(report) \(context())")
                }
                if why == .busy, !Planner.isBusy(b, before) { fail("refused-as-busy-while-not-busy", "\(b) \(context())") }
                if why == .wrongZone {
                    let wanted = Planner.want(b, before, config, world)
                    let wrong = procs.contains { $0.bundleID == b && !Planner.isForeign($0, before) && !inZone($0, wanted, before) }
                    if !wrong { fail("refused-for-the-wrong-zone-only-when-there-is-one", "\(b) \(context())") }
                }
            case .nothingToRestart:
                switch event {
                case .userRelaunch(let asked, _) where asked == b:
                    let wanted = Planner.want(b, before, config, world)
                    let candidates = procs.filter {
                        $0.bundleID == b && !inZone($0, wanted, before) && !(Planner.isForeign($0, before) && visibleInstances(b).count > 1)
                    }
                    if !candidates.isEmpty { fail("nothing-to-restart-means-nothing", "\(b) \(context())") }
                case .userCancelRelaunch(let asked) where asked == b: break
                case .userResolveIntent(let asked, _) where asked == b: break
                default: fail("a-report-has-a-cause", "\(report) \(context())")
                }
            case .waitingForQuit:
                if case .terminating? = before.intents[b]?.phase, state.intents[b]?.phase == .waitingQuit {} else {
                    fail("a-report-has-a-cause", "\(report) \(context())")
                }
            case .abandoned:
                if before.intents[b] == nil || (state.intents[b] != nil && !replaced.contains(b)) {
                    fail("a-report-has-a-cause", "\(report) \(context())")
                }
            }
        }
        if case .launchCompleted(let b, let id, _) = event {
            // A completion is honoured while its launch is in flight, or overdue but not yet given up.
            var heard = before.pendingLaunches[b]?.opID == id
            if let late = before.lateLaunches[id], late.bundleID == b, !reached(late.pending.openedAt, t.intentExpiry) { heard = true }
            let answers = kinds(b).filter {
                switch $0 {
                case .launched, .delivered, .misdelivered, .launchFailed: return true
                default: return false
                }
            }
            if answers.count != (heard && overtaken != b ? 1 : 0) { fail("a-completion-is-reported-once", "\(b) \(kinds(b)) \(context())") }
        }
        for (b, pending) in before.pendingLaunches where reached(pending.openedAt, t.launchTimeout) && !starting {
            if !kinds(b).contains(.launchStalled) { fail("a-stalled-launch-is-reported", "\(b) \(context())") }
        }

        // --- Requests: every one is answered in the step that takes it, by a report or by the
        // operation it starts.
        func answers(_ b: BundleID) -> [AppReport.Kind] {
            // What a deadline that happens to pass in the same step says is not an answer.
            kinds(b).filter { $0 != .launchStalled && $0 != .waitingForQuit && $0 != .abandoned(.expired) }
        }
        switch event {
        case .userLaunch(let b, _, let urls, _):
            let issued = launches.filter { $0.bundleID == b }.count
            let refused = kinds(b).filter { if case .launchIgnored = $0 { return true } else { return false } }.count
            if issued + refused != 1 { fail("a-start-request-is-answered-once", "\(b) \(kinds(b)) \(context())") }
            if issued == 1, !urls.isEmpty {
                let wanted = Planner.want(b, before, config, world)
                let wrong = procs.contains { $0.bundleID == b && !Planner.isForeign($0, before) && !inZone($0, wanted, before) }
                if wrong { fail("no-address-for-an-instance-in-the-wrong-zone", "\(b) \(context())") }
            }
        case .userRelaunch(let b, let urls):
            let said = answers(b)
            if before.intents[b]?.phase == .awaitingUser {
                // The restart button answers the question: the reopen goes out now, unless the app is back.
                let request = launches.first { $0.bundleID == b }
                if request != nil ? !said.isEmpty : said != [.abandoned(.alreadyRunning)] {
                    fail("a-restart-request-is-answered-once", "\(b) \(said) \(context())")
                }
                if let request = request, !urls.isEmpty, request.urls.isEmpty { fail("addresses-dropped-without-a-word", "\(b) \(context())") }
                if let request = request, request.urls != urls, !request.urls.isEmpty {
                    fail("addresses-go-with-the-restart-they-were-given-to", "\(b) \(request.urls) \(context())")
                }
            } else {
                let began = state.intents[b] != nil && (before.intents[b] == nil || replaced.contains(b))
                let refusals = said.filter { $0 == .launchIgnored(.busy) || $0 == .nothingToRestart }.count
                if (began ? 1 : 0) + refusals != 1 || said.count != refusals {
                    fail("a-restart-request-is-answered-once", "\(b) \(said) \(context())")
                }
            }
        case .userCancelRelaunch:
            // A cancel that finds nothing to cancel is answered by whoever asked, from the phase
            // it found; the planner has nothing to report (design, restart rules).
            break
        case .userResolveIntent(let b, let reopen):
            let said = answers(b)
            if before.intents[b]?.phase == .awaitingUser {
                let issued = launches.contains { $0.bundleID == b }
                let ok = reopen ? (issued ? said.isEmpty : said == [.abandoned(.alreadyRunning)]) : said == [.abandoned(.cancelled)]
                if !ok { fail("an-answer-is-carried-out", "\(b) \(said) \(context())") }
            }
        default:
            break
        }
        for b in ChaosRun.apps where actions.contains(.askAboutIntent(b)) {
            if state.intents[b]?.phase != .awaitingUser { fail("question-about-a-running-app", "\(b) \(context())") }
        }

        // --- The ledger: an entry appears only for the process a completion names, or at a start
        // of the tool for the product of a reopen that was in flight; and it names a process the
        // tool really started.
        for key in state.ledger.keys where before.ledger[key] == nil {
            var completion = false
            if case .launchCompleted(_, _, let outcome) = event, outcome.key == key { completion = true }
            if !completion, !starting { fail("a-ledger-entry-has-a-cause", "\(key) \(context())") }
            if starting { count("adoption at a start of the tool") }
            guard let truth = body(key) else { continue }
            if truth.op == nil, !starting {
                // A repeated reopen takes an ordinary start that began soon after the hand-over
                // (and before the repeat), whose environment does not say otherwise, for the
                // product of that hand-over: the two cannot be told apart, as at a start of the tool.
                var excusable = false
                if case .launchCompleted(_, let id, _) = event,
                   let op = ops.last(where: { $0.incarnation == incarnation && $0.id == id }), let since = op.repeats {
                    let soon = key.start >= since - 1 && key.start < since + t.launchTimeout && key.start < op.issuedAt
                    var plausibleEnvironment = true
                    if case .readable(let has, _) = truth.proc.env { plausibleEnvironment = has == op.repeatsZone }
                    excusable = Planner.isOrdinaryStart(truth.proc) && soon && plausibleEnvironment
                }
                if excusable {
                    count("a repeated reopen took an ordinary start that could not be told from the hand-over's product")
                    mistaken.insert(key)
                } else {
                    fail("a-ledger-entry-names-a-process-the-tool-started", "\(key) \(context())")
                }
            }
            if truth.op == nil, starting {
                // Somebody else's process was adopted. An ordinary start soon after the hand-over,
                // in the same session, whose environment does not say otherwise, cannot be told
                // from the product; anything else can.
                let b = truth.proc.bundleID
                var excusable = false
                if case .launching(let since, let tz)? = before.intents[b]?.phase {
                    let ordinary = Planner.isOrdinaryStart(truth.proc)
                    let soon = truth.proc.key.start >= since - 1 && truth.proc.key.start < since + t.intentExpiry
                    let sameSession = world.loginTime.map { $0 <= since } ?? true
                    var plausibleEnvironment = true
                    if case .readable(let has, _) = truth.proc.env { plausibleEnvironment = has == tz }
                    excusable = ordinary && soon && sameSession && plausibleEnvironment
                }
                if excusable {
                    count("adoption of an ordinary start that could not be told from the product")
                    mistaken.insert(key)
                } else {
                    fail("adoption-of-a-process-the-tool-did-not-start", "\(key) \(context())")
                }
            }
        }
        for (key, entry) in state.ledger where before.ledger[key] != entry {
            // Written or rewritten in this step. Whatever launch the completion was for, the entry
            // of a process the tool started has to say what that process was really given.
            guard let truth = body(key), let made = truth.op, entry.tz != truth.tz else { continue }
            if ops[made].incarnation == incarnation, now < ops[made].issuedAt + t.intentExpiry {
                fail("a-ledger-entry-keeps-the-zone-its-process-was-started-with", "\(key) \(context())")
            } else {
                // The launch that made the process was issued by an earlier run, or so long ago that
                // it has been given up: the planner cannot know of it any more.
                count("ledger entry for a process made by a launch the tool had lost track of")
            }
        }
        if starting {
            for (b, intent) in before.intents {
                guard case .launching = intent.phase, let index = promises[b]?.reopenOp, let key = ops[index].product,
                      let truth = body(key), truth.visible else { continue }
                if state.ledger[key] == nil || state.intents[b] != nil { fail("the-product-of-a-reopen-in-flight-is-adopted", "\(b) \(context())") }
            }
        }

        // --- What the tool says about a process is true: "in effect" only for a process that
        // really has the target zone.
        for p in procs where !mistaken.contains(p.key) {
            guard let target = Planner.target(p.bundleID, state, config, world), let truth = body(p.key) else { continue }
            if case .active = Planner.classify(p, state, config, world), !Planner.same(truth.tz ?? world.systemZone, target) {
                // A known limit, the same as for the ledger above: a launch that an earlier run
                // of the tool handed to the system, or one given up long ago, can go through
                // after all, and this run cannot know of it. When a launch of this run is then
                // handed to the process it made, the process is entered with this run's zone.
                if let made = truth.op, ops[made].incarnation != incarnation || now >= ops[made].issuedAt + t.intentExpiry {
                    if lostTrack.insert(p.key).inserted { count("in effect claimed for a process made by a launch the tool had lost track of") }
                } else {
                    fail("claims-in-effect-for-a-process-in-another-zone", "\(p.key) \(p.bundleID) \(context())")
                }
            }
        }
        // Building the rows the menu shows must work in every state.
        if steps % 8 == 0 { _ = Planner.rows(state, config: config, world: world) }

        // --- The loop guard pauses an app only after it has been restarted often enough.
        for b in state.guardState.paused where !before.guardState.paused.contains(b) {
            let recent = (autoStarts[b] ?? []).filter { now - $0 < t.guardWindow }
            if recent.count < t.guardLimit - 1 { fail("paused-only-by-the-guard", "\(b) \(context())") }
        }

        // --- What the checker carries over to the next step.
        switch event {
        case .powerOff:
            lastPowerOff = now
            userActedSincePowerOff = false
        case .beginShutdown:
            shuttingDown = true
        case .userRelaunch, .userLaunch, .userResolveIntent, .userCancelRelaunch, .userResume, .userPauseWarm, .toolStarted,
             .procsChanged, .tick, .configChanged, .carrierChanged, .syncCommitted, .launchCompleted, .terminateRefused,
             .terminateNotSent, .verification, .exitChecked:
            break
        }
        for p in procs where !Planner.operationInProgress(p.bundleID, state) { evaluated.insert(p.key) }
        evaluated.formIntersection(aliveKeys)
        firstStep = false
    }

    /// Design, classification rule 5 and the restart rules: an automatic repair is for a process
    /// that just appeared, that the tool did not start, that is an ordinary start and the only
    /// instance, when the rule allows it, the guard allows it, and neither a logout nor the
    /// tool's own exit is under way.
    private func checkAutomaticRepair(_ b: BundleID, _ intent: Intent, _ before: EngineState, _ context: String) {
        let now = world.now
        guard intent.victims.count == 1, let p = world.procs.first(where: { $0.key == intent.victims[0] }),
              let truth = body(p.key) else {
            fail("automatic-repair-has-one-victim", "\(b) \(context)")
            return
        }
        // What the event of this very step changed (a completion entered in the ledger, a proof
        // granted, an app demoted or resumed) counts: the repair is decided after it.
        if state.ledger[p.key] != nil { fail("no-automatic-repair-of-an-own-launch", "\(b) \(context)") }
        if let index = truth.op {
            let op = ops[index]
            if op.incarnation == incarnation, now - op.issuedAt < t.intentExpiry {
                fail("no-automatic-repair-of-a-launch-the-tool-still-has-on-record", "\(b) \(context)")
            } else if disowned.contains(p.key) {
                // The system itself named this process as what the repeated reopen was handed to.
                fail("automatic-repair-of-the-product-a-repeated-reopen-landed-on", "\(b) \(context)")
            } else {
                // A launch that was in flight when the tool died, or that went through after the
                // tool had given up on it: the tool has no way of knowing it is its own.
                count("automatic repair of a launch the tool had lost track of")
            }
        }
        if !Planner.isOrdinaryStart(p) { fail("automatic-repair-only-of-an-ordinary-start", "\(b) \(context)") }
        if visibleInstances(b).count != 1 { fail("automatic-repair-only-of-the-only-instance", "\(b) \(context)") }
        if !config.enabled || config.rules[b]?.enforce != .auto { fail("automatic-repair-only-when-the-rule-says-so", "\(b) \(context)") }
        if state.guardState.paused.contains(b) { fail("no-automatic-repair-while-paused", "\(b) \(context)") }
        let proof = "\(b)|\(world.osBuild)"
        if state.autoDemoted.contains(proof) { fail("no-automatic-repair-after-a-failed-quit", "\(b) \(context)") }
        if world.autoNeedsLocalProof, !state.autoProven.contains(proof) { fail("no-automatic-repair-without-local-proof", "\(b) \(context)") }
        if AppFamily.of(b) == .firefox, p.env == .unreadable { fail("no-automatic-repair-of-an-unreadable-firefox", "\(b) \(context)") }
        let failedCheck = state.verify[VerifyKey(bundleID: b, appVersion: world.appVersions[b] ?? "", osBuild: world.osBuild, injection: .explicitEnv)] == .fail
        if failedCheck { fail("no-automatic-repair-where-the-zone-was-shown-not-to-take-effect", "\(b) \(context)") }
        let age = now - p.key.start
        var relaxed = false
        if firstStep, let login = world.loginTime, world.toolStart - login <= t.loginGrace, p.key.start >= login { relaxed = true }
        if age >= t.repairWindow, !relaxed { fail("automatic-repair-only-of-a-young-process", "\(b) age \(age) \(context)") }
        if evaluated.contains(p.key) { fail("automatic-repair-only-when-the-process-appears", "\(b) \(context)") }
        if let last = lastPowerOff, now - last < t.powerOffResume, !userActedSincePowerOff {
            fail("no-automatic-repair-while-a-logout-may-be-in-progress", "\(b) \(context)")
        }
        if shuttingDown { fail("no-automatic-repair-while-shutting-down", "\(b) \(context)") }
        var recent = (autoStarts[b] ?? []).filter { now - $0 < t.guardWindow }
        if recent.count >= t.guardLimit - 1 { fail("the-guard-stops-the-third-automatic-repair", "\(b) \(recent.map { now - $0 }) \(context)") }
        recent.append(now)
        autoStarts[b] = recent
    }

    /// A reopen whose launch has outlived the launch timeout: it no longer blocks its app.
    private func isOverdue(_ b: BundleID, _ old: Intent, _ before: EngineState) -> Bool {
        guard case .launching = old.phase else { return false }
        guard let pending = before.pendingLaunches[b] else { return true }
        return pending.openedAt + t.launchTimeout <= world.now
    }

    private func takesOver(_ event: Event, _ b: BundleID, _ old: Intent, _ before: EngineState) -> Bool {
        guard isOverdue(b, old, before) else { return false }
        switch event {
        case .userLaunch(let asked, _, _, _): return asked == b
        case .userRelaunch(let asked, _): return asked == b
        default:
            // Or the repair of an instance that turned up in the meantime.
            if case .terminating(let since)? = state.intents[b]?.phase, since == world.now, state.intents[b]?.source == .auto { return true }
            return false
        }
    }

    /// Design, restart rules: an app the tool quit is reopened. The ways a promise may end are
    /// few, and each has its condition.
    private func checkPromiseEnd(_ b: BundleID, _ old: Intent, _ how: AppReport.Kind, _ event: Event, _ ownInstanceRuns: Bool,
                                 _ aliveKeys: Set<ProcKey>, _ overdue: Bool, _ context: String) {
        let now = world.now
        switch how {
        case .launched, .delivered, .misdelivered:
            guard case .launching = old.phase, case .launchCompleted(let about, let id, let outcome) = event, about == b else {
                fail("a-promise-is-kept-by-its-own-launch", "\(b) \(context)")
                return
            }
            let op = ops.last { $0.incarnation == incarnation && $0.id == id }
            if how != .launched, let key = outcome.key, let landed = world.procs.first(where: { $0.key == key }),
               Planner.isForeign(landed, state), op?.pre.contains(key.pid) == true {
                // The planner saw that instance when it sent the open and did not ask for a new one.
                fail("reopen-absorbed-by-a-foreign-instance", "\(b) \(context)")
            }
            if let op = op, let serial = promises[b]?.serial, op.kind != .reopen(serial) {
                fail("completion-of-another-launch-ends-the-promise", "\(b) \(context)")
            }
        case .abandoned(.cancelled):
            switch (event, old.phase) {
            case (.userCancelRelaunch(let asked), .waitingQuit) where asked == b: break
            case (.userCancelRelaunch(let asked), .awaitingUser) where asked == b: break
            case (.userCancelRelaunch(let asked), .launching) where asked == b && overdue: break
            case (.userResolveIntent(let asked, false), .awaitingUser) where asked == b: break
            default: fail("only-the-user-cancels", "\(b) \(old.phase) \(context)")
            }
        case .abandoned(.expired):
            switch old.phase {
            case .waitingQuit, .awaitingUser:
                if now < old.createdAt + t.intentExpiry - 1e-6 { fail("nothing-expires-early", "\(b) \(context)") }
            case .launching(let since, _):
                if now < since + t.intentExpiry - 1e-6 { fail("nothing-expires-early", "\(b) \(context)") }
            case .terminating, .reopening:
                fail("a-restart-under-way-does-not-expire", "\(b) \(context)")
            }
        case .abandoned(.alreadyRunning):
            if !ownInstanceRuns { fail("already-running-means-it-runs", "\(b) \(context)") }
            if old.victims.contains(where: { aliveKeys.contains($0) }) { fail("already-running-is-not-said-of-the-victims", "\(b) \(context)") }
        case .abandoned(.powerOff):
            fail("power-off-is-said-only-at-a-power-off", "\(b) \(context)")
        default:
            fail("a-promise-ends-with-exactly-one-report", "\(b) \(how) \(context)")
        }
    }

    /// Design: a tool that died while a reopen was in flight adopts the new instance if it runs
    /// and repeats the reopen if not; an old promise continues while its app still runs and is
    /// asked about once the app is gone. Nothing is dropped silently after an abnormal exit.
    private func checkPromiseEndedAtStart(_ b: BundleID, _ old: Intent, _ afterCrash: Bool, _ ownInstanceRuns: Bool,
                                          _ aliveKeys: Set<ProcKey>, _ context: String) {
        if !afterCrash { return }
        if ownInstanceRuns { return }
        let victimsAlive = old.victims.contains { aliveKeys.contains($0) }
        if victimsAlive, world.now - old.createdAt >= t.intentExpiry { return }
        fail("a-promise-is-not-dropped-at-a-start-after-a-crash", "\(b) \(old.phase) \(context)")
    }

    // MARK: Things that happen

    private func coldStart(_ b: BundleID, foreign: Bool) {
        if openInHand(b) { return }
        let target = Planner.want(b, state, config, world)
        let tz: String? = rng.chance(0.12) ? target : nil
        let ago = rng.chance(0.8) ? 0 : rng.uniform(0, 6 * t.repairWindow)
        let hidden = knobs.listLag && rng.chance(0.15)
        let key = spawn(b, tz: tz, parentIsLaunchd: foreign ? rng.chance(0.3) : true,
                        args: foreign ? ["--user-data-dir=/tmp/profile-\(nextPID)"] : [], start: world.now - ago, op: nil, visible: !hidden)
        note("  somebody starts \(b) as \(key)\(foreign ? " (foreign)" : "") tz \(tz ?? "-")\(hidden ? " (not listed yet)" : "")")
        if hidden { at(rng.uniform(0.05, 2), .listed(key)) } else if rng.chance(0.9) { send(.procsChanged) }
    }

    private func userQuits(_ b: BundleID) {
        let running = bodies.filter { $0.proc.bundleID == b }
        guard !running.isEmpty else { return }
        let key = rng.pick(running).proc.key
        note("  the user quits \(key)")
        process(.exit(key))
    }

    private func changeConfig(_ b: BundleID) {
        switch rng.below(8) {
        case 0, 1:
            config.enabled.toggle()
        case 2, 3, 4:
            if var rule = config.rules[b] {
                if rng.chance(0.4) {
                    config.rules[b] = nil
                } else {
                    rule.enforce = rule.enforce == .auto ? .ask : .auto
                    config.rules[b] = rule
                }
            } else {
                config.rules[b] = Rule(mode: .follow, enforce: rng.chance(0.7) ? .auto : .ask)
            }
        default:
            config.manualZone = config.manualZone == ChaosRun.zones[0] ? ChaosRun.zones[1] : ChaosRun.zones[0]
        }
        note("  configuration: enabled \(config.enabled), zone \(config.manualZone), rule of \(b) \(String(describing: config.rules[b]))")
        send(.configChanged)
    }

    private func crash() {
        note("  the tool is killed")
        count("crash")
        die()
        downtime(rng.chance(0.7) ? rng.uniform(0.3, 0.8 * t.crashIntentGrace) : rng.uniform(0.8 * t.crashIntentGrace, 1.5 * t.intentExpiry))
    }

    /// The tool is asked to quit: it finishes the restarts that are under way and then leaves,
    /// dropping its promises, or keeping them when a newer version takes over.
    private func quit(handover: Bool) {
        note("  the tool is asked to quit\(handover ? " (a newer version takes over)" : "")")
        count(handover ? "handover" : "quit")
        send(.beginShutdown)
        let longest = t.quitTimeout + t.reopenDelay + t.launchTimeout + 17
        let limit = handover ? longest / 4 : longest
        var waited = 0.0
        while alive, Planner.inFlight(state), waited < limit {
            advance(0.5)
            waited += 0.5
        }
        guard alive else { return }
        if !handover {
            if Planner.inFlight(state) { fail("a-shutdown-finishes-what-is-under-way", "seed \(seed), t+\(world.now - ChaosRun.epoch)") }
            send(.powerOff)
        }
        die()
        downtime(handover ? rng.uniform(0.5, 5) : rng.uniform(1, t.intentExpiry))
    }

    private func logout(real: Bool) {
        note("  a logout begins\(real ? "" : " (and is cancelled)")")
        count(real ? "logout" : "cancelled logout")
        send(.powerOff)
        guard real else { return }
        for key in bodies.map(\.proc.key) { at(rng.uniform(0.2, 4), .exit(key)) }
        advance(rng.uniform(1, 5))
        if alive, rng.chance(0.5) { send(.powerOff) }
        die()
        newSession()
    }

    private func powerCut() {
        note("  the power is cut")
        count("power cut")
        die()
        newSession()
    }

    /// The session is gone with everything in it; some time later somebody logs in again.
    private func newSession() {
        bodies.removeAll()
        schedule.removeAll()
        pendingBoot = nil
        world.now += rng.uniform(20, 3000)
        world.loginTime = world.now
        // Apps the system restores at login run before the tool does.
        for b in ChaosRun.apps where rng.chance(0.3) {
            spawn(b, tz: nil, parentIsLaunchd: true, args: [], start: world.now + rng.uniform(0, 0.015 * t.loginGrace), op: nil, visible: true)
        }
        world.now += rng.chance(0.8) ? rng.uniform(0.02, 0.2) * t.loginGrace : rng.uniform(0.2, 5) * t.loginGrace
        note("a new session; the tool starts with it")
        boot()
    }

    /// The tool died by itself: nothing reaches it until it has been started again.
    private func reviveIfDue() {
        guard !alive else { return }
        if let due = pendingBoot, due > world.now { advance(due - world.now) }
        boot()
    }

    private func randomStep() {
        let b = rng.pick(ChaosRun.apps)
        let roll = rng.below(100)
        // In a calm run most of what would end the tool or the session does not happen.
        if calm, roll >= 70, roll < 82, !rng.chance(0.15) { return }
        switch roll {
        case 0..<16:
            coldStart(b, foreign: false)
        case 16..<21:
            if knobs.foreign { coldStart(b, foreign: true) }
        case 21..<30:
            userQuits(b)
        case 30..<40:
            note("  the user asks to restart \(b)")
            send(.userRelaunch(bundleID: b, urls: rng.chance(0.3) ? ["https://example.com/"] : []))
        case 40..<50:
            note("  the user asks to start \(b)")
            send(.userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: rng.chance(0.3) ? ["https://example.com/"] : [], args: []))
        case 50..<53:
            send(.userCancelRelaunch(b))
        case 53..<55:
            send(.userResume(b))
        case 55..<59:
            if let asked = asks.popLast(), rng.chance(0.85) {
                send(.userResolveIntent(bundleID: asked, reopen: rng.chance(0.6)))
            } else if rng.chance(0.2) {
                send(.userResolveIntent(bundleID: b, reopen: rng.chance(0.5)))
            }
        case 59..<67:
            if knobs.configChanges { changeConfig(b) }
        case 67..<69:
            if knobs.quirks { if refuses.contains(b) { refuses.remove(b) } else { refuses.insert(b) } }
        case 69..<70:
            if knobs.quirks { if respawns.contains(b) { respawns.remove(b) } else if rng.chance(0.5) { respawns.insert(b) } }
        case 70..<75:
            if knobs.crashes { crash() }
        case 75..<77:
            if knobs.crashes { quit(handover: false) }
        case 77..<78:
            if knobs.crashes { quit(handover: true) }
        case 78..<80:
            if knobs.power { logout(real: false) }
        case 80..<81:
            if knobs.power { logout(real: true) }
        case 81..<82:
            if knobs.power { powerCut() }
        case 82..<83:
            let key = VerifyKey(bundleID: b, appVersion: "1.0", osBuild: "26A1", injection: .explicitEnv)
            send(.verification(key, rng.chance(0.5) ? .fail : .pass))
        case 83..<86:
            send(rng.chance(0.5) ? .tick : .procsChanged)
        default:
            break
        }
    }

    func run(operations: Int) {
        note("the tool starts for the first time")
        send(.toolStarted(afterCrash: false))
        for _ in 0..<operations {
            switch rng.below(10) {
            case 0: advance(rng.uniform(0.5 * t.crashIntentGrace, 1.2 * t.intentExpiry))
            case 1, 2: advance(rng.uniform(0.25 * t.quitTimeout, 1.5 * t.quitTimeout))
            default: advance(rng.uniform(0.05, 0.25 * t.quitTimeout))
            }
            reviveIfDue()
            randomStep()
        }
        // Everything comes to rest: no promise, no launch and no ledger entry outlives its reason.
        resting = true
        reviveIfDue()
        refuses = []
        advance(2 * t.intentExpiry + 2 * t.launchTimeout + 5 * t.observeInterval)
        refreshWorld()
        let rest = "seed \(seed), at rest"
        if !state.intents.isEmpty { fail("nothing-is-left-at-rest", "promises of \(state.intents.keys.sorted()) \(rest)") }
        if !state.pendingLaunches.isEmpty { fail("nothing-is-left-at-rest", "launches in flight \(rest)") }
        if !state.lateLaunches.isEmpty { fail("nothing-is-left-at-rest", "overdue launches \(rest)") }
        if !Set(state.ledger.keys).isSubset(of: Set(world.procs.map(\.key))) { fail("nothing-is-left-at-rest", "ledger \(rest)") }
        if state.persisted != disk { fail("the-disk-has-the-last-state", rest) }
    }

    // MARK: Printing

    private func describe(_ event: Event) -> String {
        switch event {
        case .launchCompleted(let b, let id, let outcome):
            return "launchCompleted(\(b), op \(id), \(outcome.key.map { "\($0)" } ?? "failed: \(outcome.error ?? "")"))"
        default:
            return "\(event)".replacingOccurrences(of: "ZCCore.", with: "")
        }
    }

    private func describe(_ action: Action) -> String {
        switch action {
        case .launch(let r):
            return "launch(\(r.bundleID), op \(r.opID), TZ \(r.environment["TZ"] ?? "-"), new \(r.newInstance), urls \(r.urls.count))"
        case .wake(let time):
            return String(format: "wake(+%.3f)", time - world.now)
        case .report(let r):
            return "report(\(r.bundleID): \(r.kind))".replacingOccurrences(of: "ZCCore.", with: "")
        default:
            return "\(action)".replacingOccurrences(of: "ZCCore.", with: "")
        }
    }
}

/// Seeded random runs of the engine, with the engine rules of the design checked after every step.
/// The seeds are fixed, so a failure can be repeated; `ZC_CHAOS_TRACE=<seed>` prints what happened.
final class PlannerChaosTests: XCTestCase {

    typealias Broken = [String: (count: Int, seed: UInt64, detail: String)]

    /// Runs `seeds` and returns, for every rule that was broken, how often and where first.
    private func campaign(_ name: String, seeds: [UInt64], operations: Int, knobs: ChaosRun.Knobs) -> Broken {
        var broken: Broken = [:]
        var steps = 0
        var counters: [String: Int] = [:]
        let listed = ProcessInfo.processInfo.environment["ZC_CHAOS_LIST"]
        for seed in seeds {
            let run = ChaosRun(seed: seed, knobs: knobs)
            run.run(operations: operations)
            steps += run.steps
            for (what, n) in run.counters { counters[what, default: 0] += n }
            for violation in run.violations {
                if let listed = listed, violation.rule.contains(listed) { print("CHAOS LIST \(violation.rule): \(violation.detail)") }
                if let known = broken[violation.rule] {
                    broken[violation.rule] = (known.count + 1, known.seed, known.detail)
                } else {
                    broken[violation.rule] = (1, seed, violation.detail)
                }
            }
        }
        if ProcessInfo.processInfo.environment["ZC_CHAOS_VERBOSE"] != nil {
            print("CHAOS \(name): \(seeds.count) runs, \(steps) steps; \(counters.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; "))")
            for (rule, info) in broken.sorted(by: { $0.key < $1.key }) {
                print("CHAOS \(name) BROKEN \(rule) [\(ChaosRun.pendingRules[rule] ?? "new")] in \(info.count) runs; first: \(info.detail)")
            }
        }
        return broken
    }

    private func assertNothingBroken(_ name: String, seeds: Range<UInt64>, operations: Int, knobs: ChaosRun.Knobs = ChaosRun.Knobs(),
                                     file: StaticString = #filePath, line: UInt = #line) {
        let broken = campaign(name, seeds: ChaosRandom.spaced(seeds.lowerBound, UInt64(seeds.count)), operations: operations, knobs: knobs)
        for (rule, info) in broken.sorted(by: { $0.key < $1.key }) {
            XCTFail("\(name): rule \"\(rule)\" broken in \(info.count) of \(seeds.count) runs; first: \(info.detail)", file: file, line: line)
        }
    }

    /// Time constants of the kind continuous integration uses: everything happens sooner, so
    /// more of the engine's deadlines fall inside one run.
    static var shortTiming: Timing {
        var timing = Timing()
        timing.repairWindow = 4
        timing.quitTimeout = 6
        timing.reopenDelay = 1
        timing.intentExpiry = 90
        timing.crashIntentGrace = 15
        timing.guardWindow = 60
        timing.loginGrace = 30
        timing.powerOffResume = 40
        timing.observeInterval = 11
        timing.launchTimeout = 12
        timing.ledgerGrace = 5
        return timing
    }

    func testEverythingAtOnce() {
        assertNothingBroken("everything", seeds: 1..<71, operations: 60)
    }

    func testEverythingAtOnceWithShortTimeConstants() {
        var knobs = ChaosRun.Knobs()
        knobs.timing = PlannerChaosTests.shortTiming
        assertNothingBroken("short time constants", seeds: 1000..<1070, operations: 60, knobs: knobs)
    }

    func testAToolThatNeverDies() {
        var knobs = ChaosRun.Knobs()
        knobs.crashes = false
        knobs.midStepCrashes = false
        knobs.power = false
        assertNothingBroken("no deaths", seeds: 2000..<2040, operations: 80, knobs: knobs)
    }

    func testAMachineWithoutSurprises() {
        var knobs = ChaosRun.Knobs()
        knobs.launchFailures = false
        knobs.stalls = false
        knobs.listLag = false
        knobs.quirks = false
        knobs.foreign = false
        assertNothingBroken("well-behaved machine", seeds: 3000..<3040, operations: 80, knobs: knobs)
    }

    /// The seeds of a campaign do not share their random numbers (consecutive seeds do).
    func testTheSeedsOfACampaignDoNotShareTheirRandomNumbers() {
        func draws(_ seed: UInt64, _ count: Int) -> [UInt64] {
            var random = ChaosRandom(seed: seed)
            return (0..<count).map { _ in random.next() }
        }
        let seeds = ChaosRandom.spaced(1000, 3)
        let first = Set(draws(seeds[0], 50_000))
        XCTAssertTrue(first.isDisjoint(with: draws(seeds[1], 50_000)))
        XCTAssertTrue(first.isDisjoint(with: draws(seeds[2], 50_000)))
        // What the spacing is for: next to each other, two seeds draw the same numbers one apart.
        XCTAssertEqual(Array(draws(1000, 100).dropFirst()), Array(draws(1001, 99)))
    }

    /// The same seed gives the same run, step for step: a failure can always be repeated.
    func testARunCanBeRepeated() {
        func fingerprint(_ seed: UInt64) -> String {
            let run = ChaosRun(seed: seed)
            run.tracing = true
            run.run(operations: 40)
            return run.trace.joined(separator: "\n")
        }
        XCTAssertEqual(fingerprint(7), fingerprint(7))
        XCTAssertNotEqual(fingerprint(7), fingerprint(8))
    }

    /// Wider exploration, off by default:
    /// `ZC_CHAOS_RUNS=5000 ZC_CHAOS_VERBOSE=1 swift test --filter PlannerChaosTests/testExploration`.
    ///
    /// - `ZC_CHAOS_PENDING=1` also checks the rules in `ChaosRun.pendingRules`, which are broken today.
    /// - `ZC_CHAOS_SHORT=1` uses the short time constants; `ZC_CHAOS_ODD=1` uses time constants
    ///   whose sums are not exact, which today trips the "...-is-acted-on" rules (finding L10).
    /// - `ZC_CHAOS_NODEATH=1` keeps the tool and the session alive throughout.
    /// - `ZC_CHAOS_FIRST` and `ZC_CHAOS_OPS` set the first seed and the length of a run;
    ///   `ZC_CHAOS_STRIDE` sets how far the seeds of the runs are apart (see `ChaosRandom`).
    /// - `ZC_CHAOS_LIST=<part of a rule name>` prints every run that breaks such a rule,
    ///   `ZC_CHAOS_TRACE=<seed>` prints one run step by step.
    func testExploration() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["ZC_CHAOS_RUNS"], let runs = UInt64(text), runs > 0 else {
            throw XCTSkip("set ZC_CHAOS_RUNS to explore")
        }
        var knobs = ChaosRun.Knobs()
        knobs.pending = environment["ZC_CHAOS_PENDING"] != nil
        if environment["ZC_CHAOS_SHORT"] != nil { knobs.timing = PlannerChaosTests.shortTiming }
        if environment["ZC_CHAOS_ODD"] != nil {
            knobs.timing = PlannerChaosTests.shortTiming
            knobs.timing.quitTimeout = 6.3
            knobs.timing.reopenDelay = 0.7
            knobs.timing.launchTimeout = 12.1
            knobs.timing.intentExpiry = 90.3
            knobs.timing.observeInterval = 11.3
            knobs.timing.powerOffResume = 40.7
        }
        if environment["ZC_CHAOS_NODEATH"] != nil {
            knobs.crashes = false
            knobs.midStepCrashes = false
            knobs.power = false
        }
        let first = UInt64(environment["ZC_CHAOS_FIRST"] ?? "") ?? 100_000
        let operations = Int(environment["ZC_CHAOS_OPS"] ?? "") ?? 120
        let stride = UInt64(environment["ZC_CHAOS_STRIDE"] ?? "") ?? ChaosRandom.stride
        let broken = campaign("exploration", seeds: ChaosRandom.spaced(first, runs, stride: stride), operations: operations, knobs: knobs)
        if let seedText = environment["ZC_CHAOS_TRACE"], let seed = UInt64(seedText) {
            let run = ChaosRun(seed: seed, knobs: knobs)
            run.tracing = true
            run.run(operations: operations)
            print("CHAOS TRACE of seed \(seed): \(run.violations)")
            print(run.trace.joined(separator: "\n"))
        }
        XCTAssertTrue(broken.isEmpty, "\(broken.keys.sorted())")
    }
}
