import Foundation

/// What continuous integration has actually exercised. Above it, behaviour is assumed, not known.
public enum Compatibility {
    /// The highest macOS version a hosted runner offered when this version of the tool was built.
    public static let highestTestedOS: [Int] = [27, 0, 1]

    /// Compares version numbers component by component; missing components count as zero.
    public static func isAbove(_ version: [Int], _ other: [Int]) -> Bool {
        for index in 0..<max(version.count, other.count) {
            let a = index < version.count ? version[index] : 0
            let b = index < other.count ? other[index] : 0
            if a != b { return a > b }
        }
        return false
    }
}

/// Everything the planner needs to know about the machine at one moment.
public struct PlatformSnapshot: Equatable, Sendable {
    public var systemZone: ZoneID
    /// Every instance of every managed app, plus regular apps without a rule.
    public var procs: [Proc]
    /// The zone found in the login session's environment, if any.
    public var sessionZone: ZoneID?
    /// That zone is the tool's own and about to go again (see `World.sessionZoneIsTransient`).
    public var sessionZoneIsTransient = false
    /// Apps the self-check is running an instance of right now (see `World.underCheck`).
    public var underCheck: Set<BundleID> = []
    public var loginTime: Timestamp?
    public var osBuild: String
    public var osVersion: [Int]
    public var appVersions: [BundleID: String]
    public var appPaths: [BundleID: String]
    /// Display names, for the menu.
    public var appNames: [BundleID: String]

    public init(systemZone: ZoneID, procs: [Proc] = [], sessionZone: ZoneID? = nil, loginTime: Timestamp? = nil,
                osBuild: String = "", osVersion: [Int] = [], appVersions: [BundleID: String] = [:],
                appPaths: [BundleID: String] = [:], appNames: [BundleID: String] = [:]) {
        self.systemZone = systemZone
        self.procs = procs
        self.sessionZone = sessionZone
        self.loginTime = loginTime
        self.osBuild = osBuild
        self.osVersion = osVersion
        self.appVersions = appVersions
        self.appPaths = appPaths
        self.appNames = appNames
    }
}

/// The operating system as the engine uses it. One implementation talks to macOS; tests use a simulated one.
///
/// Everything is called from one thread, and `launch`'s completion must come back on that same thread.
public protocol EnginePlatform: AnyObject {
    func now() -> Timestamp
    /// `managed` are the apps the engine cares about even when they are not regular apps or not running.
    func snapshot(managed: Set<BundleID>) -> PlatformSnapshot
    /// Asks an instance to quit gracefully. `false` when the request could not even be sent.
    func terminate(_ key: ProcKey) -> Bool
    func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void)
    /// Arrange for the engine's `wake()` to be called at this time. A later call replaces an earlier one.
    func scheduleWake(at time: Timestamp)
    func log(_ line: String)
}

/// Runs the planner against a platform: turns notifications into events, builds the world for each
/// step, and carries out the actions that come back, in order.
public final class EngineDriver {
    public private(set) var config: Config
    public private(set) var state: EngineState
    /// The world of the most recent step.
    public private(set) var world: World
    public private(set) var appNames: [BundleID: String] = [:]

    private let platform: EnginePlatform
    private let save: (EngineState) -> Void
    private let toolStart: Timestamp
    private var queue: [Event] = []
    private var draining = false
    private var stopped = false

    /// Called after every batch of events, when what the UI shows may have changed.
    public var onChange: (() -> Void)?
    public var onAskAboutIntent: ((BundleID) -> Void)?
    /// Outcomes of what was asked for: whoever is waiting for an app hears about it here.
    public var onReport: ((AppReport) -> Void)?
    /// Whether the last save reached the disk. Without it, saves are taken to work.
    public var stateIsOnDisk: (() -> Bool)?
    /// Set when a quit request of the step being carried out was held back because the promise
    /// to reopen could not be saved: the other quit requests of that step are held back too.
    private var quitsHeld = false
    /// Runs one fresh exit check for a keep-warm launch. Without one, the answer is "not confirmed".
    public var exitCheck: ((BundleID, @escaping (Bool) -> Void) -> Void)?

    /// A single notification can never legitimately need this many planner steps; more means a loop.
    static let maxStepsPerDrain = 500

    public init(platform: EnginePlatform, config: Config, state: EngineState, save: @escaping (EngineState) -> Void) {
        self.platform = platform
        self.config = config
        self.state = state
        self.save = save
        toolStart = platform.now()
        world = World(now: toolStart, systemZone: "", toolStart: toolStart)
        world = makeWorld(platform.snapshot(managed: managedBundles()))
    }

    /// The first evaluation. `afterCrash` is derived from what the previous run left on disk.
    public func start() {
        let afterCrash = !state.cleanShutdown
        send(.toolStarted(afterCrash: afterCrash))
    }

    public func send(_ event: Event) {
        guard !stopped else { return }
        queue.append(event)
        drain()
    }

    /// The tool is exiting: what is on disk now is final, so nothing that still arrives is acted on.
    public func stop() {
        stopped = true
        queue.removeAll()
    }

    /// The platform's timer fired.
    public func wake() { send(.tick) }

    public func setConfig(_ newConfig: Config) {
        config = newConfig
        send(.configChanged)
    }

    /// Re-reads the machine without an event of its own, so that `world` and the rows are current.
    public func refresh() { send(.tick) }

    public func rows() -> [AppRow] {
        Planner.rows(state, config: config, world: world)
    }

    private func managedBundles() -> Set<BundleID> {
        Set(config.rules.keys).union(state.intents.keys).union(state.pendingLaunches.keys)
    }

    private func makeWorld(_ snapshot: PlatformSnapshot) -> World {
        appNames = snapshot.appNames
        var made = World(now: platform.now(), systemZone: snapshot.systemZone, procs: snapshot.procs,
                         sessionZone: snapshot.sessionZone, loginTime: snapshot.loginTime, toolStart: toolStart,
                         osBuild: snapshot.osBuild,
                         autoNeedsLocalProof: Compatibility.isAbove(snapshot.osVersion, Compatibility.highestTestedOS),
                         appVersions: snapshot.appVersions, appPaths: snapshot.appPaths)
        made.sessionZoneIsTransient = snapshot.sessionZone != nil && snapshot.sessionZoneIsTransient
        made.underCheck = snapshot.underCheck
        return made
    }

    private func drain() {
        guard !draining else { return }
        draining = true
        defer {
            draining = false
            onChange?()
        }
        var steps = 0
        while !queue.isEmpty {
            steps += 1
            if steps > EngineDriver.maxStepsPerDrain {
                platform.log("engine: dropped \(queue.count) events after \(steps - 1) steps in one batch")
                queue.removeAll()
                break
            }
            let event = queue.removeFirst()
            world = makeWorld(platform.snapshot(managed: managedBundles()))
            // A change of the system zone needs no event of its own: the planner compares each
            // world with the zone it saw last and records the change first.
            step(event)
        }
    }

    private func step(_ event: Event) {
        quitsHeld = false
        let actions = Planner.step(&state, config: config, world: world, event: event)
        for action in actions { perform(action) }
    }

    private func perform(_ action: Action) {
        switch action {
        case .persist:
            save(state)
        case .terminate(let key):
            // The promise to reopen is on disk before any quit is sent. When the save that came
            // with this step failed, it is tried once more; without it no instance of this step
            // is asked to quit, and the planner hears that (it is no refusal by the app).
            if !quitsHeld, let onDisk = stateIsOnDisk, !onDisk() {
                save(state)
                quitsHeld = !onDisk()
            }
            if quitsHeld {
                platform.log("not asking process \(key.pid) to quit: the promise to reopen its app could not be saved")
                queue.append(.terminateNotSent(key))
                return
            }
            if !platform.terminate(key) { queue.append(.terminateRefused(key)) }
        case .launch(let request):
            platform.launch(request) { [weak self] outcome in
                self?.send(.launchCompleted(bundleID: request.bundleID, opID: request.opID, outcome: outcome))
            }
        case .requestExitCheck(let bundleID):
            if let exitCheck = exitCheck {
                exitCheck(bundleID) { [weak self] confirmed in
                    self?.send(.exitChecked(bundleID: bundleID, confirmed: confirmed))
                }
            } else {
                queue.append(.exitChecked(bundleID: bundleID, confirmed: false))
            }
        case .wake(let time):
            platform.scheduleWake(at: time)
        case .askAboutIntent(let bundleID):
            onAskAboutIntent?(bundleID)
        case .report(let report):
            onReport?(report)
        case .log(let line):
            platform.log(line)
        }
    }
}
