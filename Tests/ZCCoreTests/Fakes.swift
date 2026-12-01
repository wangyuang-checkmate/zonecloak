import Foundation
@testable import ZCCore

/// A stand-in for macOS behind `EnginePlatform`: a table of processes, a clock, and apps that
/// quit and start the way the test says.
final class FakePlatform: EnginePlatform {
    var clock: Timestamp = 1_000_000
    var systemZone: ZoneID = "Asia/Shanghai"
    /// The zone variable of the login session, when there is one (the fake host sets it).
    var sessionZone: ZoneID?
    /// That variable is the tool's own and about to go (the fake host says so, as the app does).
    var sessionZoneIsTransient = false
    /// Apps the self-check runs an instance of right now (the app says so, as its delegate does).
    var underCheck: Set<BundleID> = []
    var osVersion = [26, 7, 2]
    var osBuild = "25G332"
    private(set) var procs: [Proc] = []
    /// Installed apps: bundle identifier -> path.
    var installed: [BundleID: String] = [:]
    /// Apps the snapshot says nothing about (the system reports paths for what it looked at).
    var pathsLeftOut: Set<BundleID> = []
    var names: [BundleID: String] = [:]

    var refusesQuit: Set<BundleID> = []
    var cannotBeAskedToQuit: Set<BundleID> = []
    var envUnreadable: Set<BundleID> = []
    var quitDelay: Double = 0.5
    var holdLaunches = false
    var nextLaunchError: String?

    private(set) var logs: [String] = []
    private(set) var launches: [LaunchRequest] = []
    private(set) var terminated: [ProcKey] = []
    private var held: [(request: LaunchRequest, completion: (LaunchOutcome) -> Void)] = []
    private var pendingExits: [(at: Timestamp, key: ProcKey)] = []
    private var wakeAt: Timestamp?
    private var nextPID: Int32 = 500

    weak var driver: EngineDriver?

    static let chrome = "com.google.Chrome"
    static let word = "com.microsoft.Word"
    static let finder = "com.apple.finder"

    init() {
        install(FakePlatform.chrome, name: "Chrome")
        install(FakePlatform.word, name: "Word")
        installed[FakePlatform.finder] = "/System/Library/CoreServices/Finder.app"
    }

    func install(_ b: BundleID, name: String) {
        installed[b] = "/Applications/\(name).app"
        names[b] = name
    }

    // MARK: EnginePlatform

    func now() -> Timestamp { clock }

    func snapshot(managed: Set<BundleID>) -> PlatformSnapshot {
        var made = PlatformSnapshot(systemZone: systemZone, procs: procs, sessionZone: sessionZone, osBuild: osBuild, osVersion: osVersion,
                                    appVersions: installed.mapValues { _ in "1.0" }, appPaths: installed.filter { !pathsLeftOut.contains($0.key) },
                                    appNames: names)
        made.sessionZoneIsTransient = sessionZoneIsTransient
        made.underCheck = underCheck
        return made
    }

    func terminate(_ key: ProcKey) -> Bool {
        guard let p = procs.first(where: { $0.key == key }) else { return false }
        if cannotBeAskedToQuit.contains(p.bundleID) { return false }
        terminated.append(key)
        if !refusesQuit.contains(p.bundleID) { pendingExits.append((at: clock + quitDelay, key: key)) }
        return true
    }

    func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) {
        launches.append(request)
        if let error = nextLaunchError {
            nextLaunchError = nil
            completion(LaunchOutcome(key: nil, error: error))
            return
        }
        if holdLaunches {
            held.append((request, completion))
            return
        }
        completion(LaunchOutcome(key: deliver(request)))
    }

    func scheduleWake(at time: Timestamp) { wakeAt = time }

    func log(_ line: String) { logs.append(line) }

    // MARK: Driving it

    private func deliver(_ request: LaunchRequest) -> ProcKey {
        if let landed = procs.first(where: { $0.bundleID == request.bundleID }), !request.newInstance { return landed.key }
        return add(request.bundleID, tz: request.environment["TZ"], parentIsLaunchd: true, extraArgs: request.arguments)
    }

    private func add(_ b: BundleID, tz: String?, parentIsLaunchd: Bool?, extraArgs: [String]?) -> ProcKey {
        let key = ProcKey(pid: nextPID, start: clock)
        nextPID += 1
        let env: EnvRead = envUnreadable.contains(b) ? .unreadable : .readable(tz: tz, hasTZFILE: false)
        procs.append(Proc(key: key, bundleID: b, bundlePath: installed[b] ?? "/Applications/\(b).app",
                          parentIsLaunchd: parentIsLaunchd, extraArgs: extraArgs, env: env))
        return key
    }

    /// An instance appears that the tool did not start.
    @discardableResult
    func coldStart(_ b: BundleID, tz: String? = nil) -> ProcKey {
        let key = add(b, tz: tz, parentIsLaunchd: true, extraArgs: [])
        driver?.send(.procsChanged)
        return key
    }

    /// An instance somebody else started in their own way: with arguments of their own, so it
    /// is no ordinary start.
    @discardableResult
    func foreignStart(_ b: BundleID, tz: String? = nil, args: [String] = ["--user-data-dir=/tmp/somebody-else"]) -> ProcKey {
        let key = add(b, tz: tz, parentIsLaunchd: true, extraArgs: args)
        driver?.send(.procsChanged)
        return key
    }

    func quit(_ key: ProcKey) {
        procs.removeAll { $0.key == key }
        driver?.send(.procsChanged)
    }

    func instances(_ b: BundleID) -> [Proc] { procs.filter { $0.bundleID == b } }

    /// The dialog that was holding the launches back has been answered.
    func completeHeldLaunches() {
        let waiting = held
        held = []
        for item in waiting { item.completion(LaunchOutcome(key: deliver(item.request))) }
        driver?.send(.procsChanged)
    }

    /// Moves the clock forward, letting quits complete and the engine's wake-ups fire on the way.
    func advance(_ seconds: Double) {
        let end = clock + seconds
        while true {
            var next = end
            if let wake = wakeAt, wake > clock, wake < next { next = wake }
            if let exit = pendingExits.map(\.at).min(), exit > clock, exit < next { next = exit }
            clock = max(clock, next)
            let due = pendingExits.filter { $0.at <= clock }
            pendingExits.removeAll { $0.at <= clock }
            for item in due { procs.removeAll { $0.key == item.key } }
            if let wake = wakeAt, wake <= clock { wakeAt = nil }
            driver?.send(due.isEmpty ? .tick : .procsChanged)
            if clock >= end { break }
        }
    }
}

/// The parts of the app the service cannot do itself, recorded instead of done.
final class FakeHost: ServiceHost {
    var external: [OwnedTarget: PlistValue] = [:]
    var failingTargets: Set<OwnedTarget> = []
    var loginItemNeedsApproval = false
    var doctorReport = DoctorReport(toolVersion: "0.1.0", osVersion: "26.7.2", osBuild: "25G332", architecture: "arm64",
                                    sip: .disabled, aboveTested: false, checks: [DoctorCheck(.launchZone, .pass)])
    /// When `false` the self-check never answers.
    var doctorAnswers = true
    private(set) var doctorRuns: [DoctorOptions] = []
    private(set) var terminated = 0
    private(set) var menuShown: [Double] = []
    private(set) var applied: [ManifestOp] = []
    weak var platform: FakePlatform?

    func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {
        doctorRuns.append(options)
        if doctorAnswers { completion(doctorReport) }
    }

    /// What the environment check finds; `environmentAnswers = false` keeps it from ever answering.
    var environment = EnvironmentFacts()
    var environmentAnswers = true
    var environmentRuns = 0
    /// Answers kept back while `environmentAnswers` is false, to be given later by a test.
    var environmentCompletions: [(EnvironmentFacts) -> Void] = []

    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {
        environmentRuns += 1
        if environmentAnswers { completion(environment) } else { environmentCompletions.append(completion) }
    }

    func showMenu(holdSeconds: Double) {
        menuShown.append(holdSeconds)
        whileMenuIsShown?()
    }
    private(set) var windowRequests: [WindowRequest] = []
    private(set) var pressed: [String] = []
    /// What the window answers; a control that is not on the page is not pressed.
    var windowFacts = ""
    var windowLines = ""
    var controls: Set<String>?
    /// When `false` the window never says that it is up.
    var windowAnswers = true
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        windowRequests.append(request)
        if windowAnswers { completion(request.wantsFacts ? windowFacts : "") }
    }
    func windowText(_ request: WindowRequest) -> String {
        windowRequests.append(request)
        return windowLines
    }
    func pressControl(_ id: String) -> String? {
        if let controls = controls, !controls.contains(id) { return "no control '\(id)' on this page" }
        pressed.append(id)
        return nil
    }
    /// What the app does when the service says the process may end (the app delegate's part).
    var onTerminate: (() -> Void)?
    /// What happens while the menu is held open (the run loop runs: timers fire, events arrive).
    var whileMenuIsShown: (() -> Void)?
    func terminate() {
        terminated += 1
        onTerminate?()
    }

    func read(_ target: OwnedTarget) -> PlistValue? { external[target] }

    func apply(_ op: ManifestOp) -> Bool {
        guard !failingTargets.contains(op.target) else { return false }
        applied.append(op)
        switch op {
        case .write(let target, let value): external[target] = value
        case .restore(let target, let prior): external[target] = prior
        }
        // As in the app: the engine hears when the session's zone variable changes.
        if op.target == .sessionEnv(name: "TZ") {
            var zone: ZoneID?
            if case .string(let value)? = external[op.target] { zone = value }
            platform?.sessionZone = zone
            platform?.sessionZoneIsTransient = zone != nil
            platform?.driver?.send(.carrierChanged(zone.map { .sessionSet($0) } ?? .sessionUnset))
        }
        return true
    }

    func installedPath(of bundleID: BundleID) -> String? { platform?.installed[bundleID] }
}
