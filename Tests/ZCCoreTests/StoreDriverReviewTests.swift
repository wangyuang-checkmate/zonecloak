import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Review of the state store, the engine driver and the command handling.
//
// `StoreDriverFindingsTests` holds the findings: every test in it failed on the code as it was
// reviewed and passes since the finding was fixed; it is named `test<id>_<what holds now>`, and
// the line above each group says what was found. `StoreDriverReviewTests` holds behaviour that
// mattered and had no test, among it the control case of each finding.

// MARK: - Helpers

/// The name `Store.writeAtomically` gives the temporary file of a write to `url`.
private func temporaryName(of url: URL) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
}

/// A write of this file fails from now on, the way it does on a full disk or for a file that
/// cannot be replaced: a directory sits where the temporary file of the atomic write is created.
private func blockWrites(of url: URL) throws {
    try FileManager.default.createDirectory(at: temporaryName(of: url), withIntermediateDirectories: false)
}

private func unblockWrites(of url: URL) {
    try? FileManager.default.removeItem(at: temporaryName(of: url))
}

private func isPlainFile(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
}

private func names(in directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
}

private let reviewCatalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Calcutta", "Europe/Berlin",
                                                "America/New_York", "Europe/Kyiv", "Europe/Kiev"])

/// A service on a fake machine, with the answers it gives collected by request id.
private final class Bench {
    let root: URL
    let store: Store
    let platform = FakePlatform()
    let host = FakeHost()
    private(set) var service: Service!
    private(set) var replies: [String: [CLIResponse]] = [:]

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-review-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        host.platform = platform
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// Starts the service from what is on disk. Calling it again is the tool starting again.
    @discardableResult
    func boot() -> Service {
        let made = Service(store: store, platform: platform, host: host, catalog: reviewCatalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        made.start()
        return made
    }

    /// The tool dies: nothing it holds in memory is used again.
    func kill() {
        platform.driver = nil
        service = nil
    }

    @discardableResult
    func send(_ command: CLICommand) -> String {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        return id
    }

    func answer(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse? {
        XCTAssertLessThanOrEqual(replies[id]?.count ?? 0, 1, "a request is answered once", file: file, line: line)
        return replies[id]?.first
    }

    func ask(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse {
        let id = send(command)
        guard let response = answer(id) else {
            XCTFail("no immediate answer to \(command)", file: file, line: line)
            return CLIResponse(id: id, exitCode: -1, output: "")
        }
        return response
    }

    func manage(_ app: BundleID, zone: String = "Asia/Tokyo", enforce: String = "ask",
                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ask(.setZone(zone)).exitCode, 0, file: file, line: line)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0, file: file, line: line)
    }

    func savedState() -> PersistedState? {
        guard let data = FileManager.default.contents(atPath: store.stateURL.path) else { return nil }
        return try? StateCoding.decode(PersistedState.self, from: data)
    }

    func savedConfig() -> Config? {
        guard let data = FileManager.default.contents(atPath: store.configURL.path) else { return nil }
        return try? StateCoding.decode(Config.self, from: data)
    }
}

/// A host whose `terminate` can be watched, for tests about the moment the process ends.
private final class ExitingHost: ServiceHost {
    var onTerminate: (() -> Void)?
    private(set) var terminations = 0
    var external: [OwnedTarget: PlistValue] = [:]

    func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {}
    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {}
    func showMenu(holdSeconds: Double) {}
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) { completion("") }
    func windowText(_ request: WindowRequest) -> String { "" }
    func pressControl(_ id: String) -> String? { nil }
    func terminate() {
        terminations += 1
        onTerminate?()
    }
    func read(_ target: OwnedTarget) -> PlistValue? { external[target] }
    func apply(_ op: ManifestOp) -> Bool {
        switch op {
        case .write(let target, let value): external[target] = value
        case .restore(let target, let prior): external[target] = prior
        }
        return true
    }
    func installedPath(of bundleID: BundleID) -> String? { nil }
    var loginItemNeedsApproval: Bool { false }
}

/// The command line against a real state directory, with app instances that arrive, serve and
/// go when the test says. One thread: time passes only while somebody sleeps.
private final class Desk {
    let root: URL
    let clientStore: Store
    let platform = FakePlatform()
    let host = FakeHost()
    private(set) var clock: Timestamp
    private(set) var startCalls = 0
    private(set) var restoreCalls = 0
    /// What became of each instance that arrived, in order.
    private(set) var arrivals: [Store.StartOutcome] = []

    private var appStore: Store?
    private var service: Service?
    private var serving = false
    private var nextPID: Int32 = 70_000
    private var alive: Set<Int32> = []
    private var appPID: Int32 = 0
    private var script: [(at: Timestamp, run: () -> Void)] = []

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-desk-\(UUID().uuidString)", isDirectory: true)
        clientStore = Store(home: root)
        host.platform = platform
        clock = platform.clock
    }

    deinit {
        appStore?.releaseLock()
        clientStore.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    var appIsRunning: Bool { service != nil }

    /// Something that happens this many seconds from now.
    func after(_ seconds: Double, _ run: @escaping () -> Void) {
        script.append((clock + seconds, run))
    }

    /// An instance of the app comes up and does what the app does first.
    @discardableResult
    func appArrives(_ origin: Store.StartOrigin) -> Store.StartOutcome {
        let pid = nextPID
        nextPID += 1
        alive.insert(pid)
        let store = Store(home: root)
        try? store.prepare()
        let outcome = store.beginAppStart(origin: origin, now: { self.clock }, pid: pid,
                                          isAlive: { self.alive.contains($0) }, sleep: { self.pass($0) })
        arrivals.append(outcome)
        guard outcome == .run else {
            alive.remove(pid)
            return outcome
        }
        platform.clock = clock
        let made = Service(store: store, platform: platform, host: host, catalog: reviewCatalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        appStore = store
        appPID = pid
        service = made
        serving = true
        made.start()
        return outcome
    }

    /// The app is ending: it no longer looks at the inbox, and still holds the lock.
    func appStopsServing() { serving = false }

    /// The process of the app is gone, and its lock with it.
    func appIsGone() {
        serving = false
        service = nil
        platform.driver = nil
        appStore?.releaseLock()
        appStore = nil
        alive.remove(appPID)
    }

    private func pass(_ seconds: Double) {
        clock += seconds
        let due = script.filter { $0.at <= clock }
        script.removeAll { $0.at <= clock }
        for item in due { item.run() }
        guard serving, let service = service else { return }
        platform.advance(clock - platform.clock)
        service.pollInbox()
        service.tick()
    }

    /// Runs one command to its end. `appArrivesAfter` is how long the app the command line
    /// starts takes to come up.
    func run(_ arguments: [String], appArrivesAfter delay: Double = 0.3,
             id: String = UUID().uuidString) -> (result: CLIClient.Result, seconds: Double) {
        let began = clock
        let environment = CLIClient.Environment(
            arguments: arguments, store: clientStore, version: "0.1.0", language: .en,
            now: { self.clock },
            sleep: { self.pass($0) },
            makeID: { id },
            startApp: {
                self.startCalls += 1
                self.after(delay) { self.appArrives(.commandLine) }
                return true
            },
            restoreOffline: { store in
                self.restoreCalls += 1
                return Service.restoreOffline(store: store, host: self.host, language: .en, now: self.clock)
            })
        let result = CLIClient.run(environment)
        return (result, clock - began)
    }
}

/// A small deterministic random source, so that a story can be told again from its seed.
private struct ReviewDice {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x2545_F491_4F6C_DD1D &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func real(_ low: Double, _ high: Double) -> Double {
        low + (high - low) * Double(next() % 1_000_000) / 1_000_000
    }

    mutating func int(_ low: Int, _ high: Int) -> Int { low + Int(next() % UInt64(high - low + 1)) }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0, items.count - 1)] }

    mutating func chance(_ p: Double) -> Bool { real(0, 1) < p }

    mutating func uuid() -> String {
        let digits = Array(String(next(), radix: 16, uppercase: true).leftPadded(to: 16)
                           + String(next(), radix: 16, uppercase: true).leftPadded(to: 16))
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(digits[$0]) }.joined(separator: "-")
    }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(0, length - count)) + self
    }
}

/// Command lines and app instances on one state directory, each on a thread of its own, run one
/// at a time under a clock that moves only when all of them sleep. What is exercised is the
/// real code: `CLIClient.run`, `Store.beginAppStart`, `Service`. What is modelled is macOS:
/// how long an app takes to come up after it was started, how long it takes to be ready once
/// it has the lock, and how long its process lingers after `ServiceHost.terminate`. An instance
/// reads the inbox every 50 ms, which stands in for the directory watcher.
private final class Town {
    final class Player {
        let name: String
        var wakeAt: Timestamp
        let order: Int
        let go = DispatchSemaphore(value: 0)
        var done = false

        init(name: String, wakeAt: Timestamp, order: Int) {
            self.name = name
            self.wakeAt = wakeAt
            self.order = order
        }
    }

    final class Instance {
        let pid: Int32
        let origin: Store.StartOrigin
        let store: Store
        var service: Service?
        var host: TownHost?
        var platform: TownPlatform?
        /// How many requests were waiting when it first looked at the inbox.
        var foundAtStart = 0
        var exiting = false
        var gone = false
        var outboxAtExit: Set<String>?

        init(pid: Int32, origin: Store.StartOrigin, store: Store) {
            self.pid = pid
            self.origin = origin
            self.store = store
        }
    }

    final class TownPlatform: EnginePlatform {
        unowned let town: Town
        init(town: Town) { self.town = town }
        func now() -> Timestamp { town.clock }
        func snapshot(managed: Set<BundleID>) -> PlatformSnapshot { PlatformSnapshot(systemZone: "Asia/Shanghai") }
        func terminate(_ key: ProcKey) -> Bool { false }
        func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) {
            completion(LaunchOutcome(key: nil, error: "nothing can be started here"))
        }
        func scheduleWake(at time: Timestamp) {}
        func log(_ line: String) {}
    }

    final class TownHost: ServiceHost {
        unowned let town: Town
        var onTerminate: (() -> Void)?
        init(town: Town) { self.town = town }
        func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {}
        func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {}
        func showMenu(holdSeconds: Double) {}
        func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) { completion("") }
        func windowText(_ request: WindowRequest) -> String { "" }
        func pressControl(_ id: String) -> String? { nil }
        func terminate() { onTerminate?() }
        func read(_ target: OwnedTarget) -> PlistValue? { town.external[target] }
        func apply(_ op: ManifestOp) -> Bool {
            switch op {
            case .write(let target, let value): town.external[target] = value
            case .restore(let target, let prior): town.external[target] = prior
            }
            return true
        }
        func installedPath(of bundleID: BundleID) -> String? { nil }
        var loginItemNeedsApproval: Bool { false }
    }

    /// Who held the state directory when a command line began.
    enum Met: Equatable {
        case nobody
        case appStarting
        case appServing
        case appLeaving
        case restoreUnderWay
    }

    struct Told: Equatable {
        var name: String
        var arguments: [String]
        var began: Timestamp
        var ended: Timestamp
        var exitCode: Int32
        var output: String
        var met: Met
    }

    struct Arrival: Equatable {
        var pid: Int32
        var origin: Store.StartOrigin
        var outcome: Store.StartOutcome
    }

    static let start: Timestamp = 2_000_000

    let root: URL
    private(set) var clock: Timestamp = Town.start
    var dice: ReviewDice
    var external: [OwnedTarget: PlistValue] = [:]

    // How the machine behaves; a story sets these before it starts.
    /// Seconds between "the command line started the app" and the instance reaching its first line.
    var launchDelay: () -> Double = { 0.3 }
    /// Seconds between an instance taking the lock and its first look at the inbox.
    var bootDelay: () -> Double = { 0.1 }
    /// Seconds a process lingers, lock still held, after the service asked the host to end it.
    var exitDelay: () -> Double = { 0.05 }
    /// Seconds a restore without the app holds the lock.
    var restoreDuration: () -> Double = { 0.2 }
    /// How often a running instance looks at the inbox. 50 ms stands for the directory watcher;
    /// 5 s is the app's timer, which is all that is left when the watcher sees nothing.
    var pollInterval = 0.05

    // What happened.
    private(set) var told: [Told] = []
    private(set) var arrivals: [Arrival] = []
    private(set) var instances: [Instance] = []
    /// Things that must never happen, noticed while the story ran.
    private(set) var broken: [String] = []
    private(set) var story: [String] = []
    /// The instance that holds the state directory, from taking the lock until its process is gone.
    private(set) var holder: Instance?

    private var actors: [Player] = []
    private var timers: [(at: Timestamp, order: Int, run: () -> Void)] = []
    private var order = 0
    private let baton = DispatchSemaphore(value: 0)
    private var alive: Set<Int32> = []
    private var nextPID: Int32 = 80_000
    private var restoring = 0

    init(seed: UInt64) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-town-\(UUID().uuidString)", isDirectory: true)
        dice = ReviewDice(seed: seed)
    }

    deinit {
        for instance in instances { instance.store.releaseLock() }
        try? FileManager.default.removeItem(at: root)
    }

    /// The story so far, for the message of a failed assertion.
    var account: String { "\n" + story.joined(separator: "\n") }

    /// The app that is running and answering, if any.
    var running: Instance? {
        guard let instance = holder, !instance.exiting, !instance.gone, instance.service != nil else { return nil }
        return instance
    }

    func told(_ name: String) -> Told? { told.first { $0.name == name } }

    private func note(_ line: String) {
        let seconds = String(Int(((clock - Town.start) * 100).rounded())).leftPadded(to: 3)
        story.append("  \(seconds.dropLast(2)).\(seconds.suffix(2)) s  \(line)")
    }

    // MARK: Scheduling

    private func nextOrder() -> Int {
        order += 1
        return order
    }

    private func spawn(_ name: String, at time: Timestamp, _ body: @escaping (Player) -> Void) {
        let actor = Player(name: name, wakeAt: time, order: nextOrder())
        actors.append(actor)
        let thread = Thread { [baton] in
            actor.go.wait()
            body(actor)
            actor.done = true
            baton.signal()
        }
        thread.stackSize = 4 << 20
        thread.start()
    }

    private func timer(at time: Timestamp, _ run: @escaping () -> Void) {
        timers.append((time, nextOrder(), run))
    }

    /// Called on an actor's own thread: everybody else runs until `seconds` have passed.
    private func nap(_ actor: Player, _ seconds: Double) {
        actor.wakeAt = clock + max(seconds, 0.000_001)
        baton.signal()
        actor.go.wait()
    }

    /// Runs the story until nothing is left to happen before `limit` (seconds from the start).
    func run(until limit: Double) {
        let end = Town.start + limit
        while true {
            let nextActor = actors.filter { !$0.done }.min { ($0.wakeAt, $0.order) < ($1.wakeAt, $1.order) }
            let nextTimer = timers.indices.min { (timers[$0].at, timers[$0].order) < (timers[$1].at, timers[$1].order) }
            var timerFirst = false
            if let index = nextTimer {
                timerFirst = nextActor.map { (timers[index].at, timers[index].order) < ($0.wakeAt, $0.order) } ?? true
            }
            if timerFirst, let index = nextTimer {
                guard timers[index].at <= end else { break }
                let item = timers.remove(at: index)
                clock = max(clock, item.at)
                item.run()
            } else if let actor = nextActor {
                guard actor.wakeAt <= end else { break }
                clock = max(clock, actor.wakeAt)
                actor.go.signal()
                if baton.wait(timeout: .now() + 120) == .timedOut {
                    broken.append("\(actor.name) never came back to the scheduler")
                    return
                }
            } else {
                break
            }
        }
        clock = max(clock, end)
    }

    /// Whether every command line and every starting instance has come to its end.
    var everybodyIsDone: Bool { actors.allSatisfy(\.done) }

    // MARK: The actors

    private func isAlive(_ pid: Int32) -> Bool {
        // A restore without the app runs in this very process and signs the lock with its real number.
        pid == getpid() ? restoring > 0 : alive.contains(pid)
    }

    private func whoHolds() -> Met {
        if restoring > 0 { return .restoreUnderWay }
        guard let instance = holder, !instance.gone else { return .nobody }
        if instance.exiting { return .appLeaving }
        return instance.service == nil ? .appStarting : .appServing
    }

    /// Something from outside happens at `time` (seconds from the start).
    func happens(at time: Double, _ what: String, _ run: @escaping () -> Void) {
        timer(at: Town.start + time) { [unowned self] in
            self.note(what)
            run()
        }
    }

    /// A command line is run at `time` (seconds from the start).
    func commandLine(_ name: String, at time: Double, _ arguments: [String]) {
        spawn("command line " + name, at: Town.start + time) { [unowned self] me in
            let store = Store(home: self.root)
            let began = self.clock
            let met = self.whoHolds()
            self.note("\(name): zonecloak \(arguments.joined(separator: " "))")
            let environment = CLIClient.Environment(
                arguments: arguments, store: store, version: "0.1.0", language: .en,
                now: { self.clock },
                sleep: { self.nap(me, $0) },
                makeID: { self.dice.uuid() },
                startApp: {
                    let delay = self.launchDelay()
                    self.note("\(name): starts the app, which takes \(Int(delay * 1000)) ms to come up")
                    self.appStarts(.commandLine, at: self.clock - Town.start + delay)
                    return true
                },
                restoreOffline: { store in
                    self.restoring += 1
                    self.note("\(name): restores without the app")
                    self.nap(me, self.restoreDuration())
                    let response = Service.restoreOffline(store: store, host: TownHost(town: self), language: .en, now: self.clock)
                    self.restoring -= 1
                    return response
                })
            let result = CLIClient.run(environment)
            let firstLine = result.output.split(separator: "\n").first.map(String.init) ?? ""
            self.note("\(name): exit \(result.exitCode) \(firstLine)")
            self.told.append(Told(name: name, arguments: arguments, began: began, ended: self.clock,
                                  exitCode: result.exitCode, output: result.output, met: met))
        }
    }

    /// An instance of the app reaches its first line at `time` (seconds from the start).
    func appStarts(_ origin: Store.StartOrigin, at time: Double) {
        spawn("app", at: Town.start + time) { [unowned self] me in
            let pid = self.nextPID
            self.nextPID += 1
            self.alive.insert(pid)
            let store = Store(home: self.root)
            try? store.prepare()
            let outcome = store.beginAppStart(origin: origin, now: { self.clock }, pid: pid,
                                              isAlive: { self.isAlive($0) }, sleep: { self.nap(me, $0) })
            self.arrivals.append(Arrival(pid: pid, origin: origin, outcome: outcome))
            self.note("app \(pid), \(origin == .plain ? "started plainly" : "started for a command"): \(outcome)")
            guard outcome == .run else {
                self.nap(me, 0.01)
                self.alive.remove(pid)
                return
            }
            let instance = Instance(pid: pid, origin: origin, store: store)
            self.instances.append(instance)
            if let other = self.holder, !other.gone {
                self.broken.append("two instances hold the state directory: \(other.pid) and \(pid)")
            }
            self.holder = instance
            self.nap(me, self.bootDelay())

            let host = TownHost(town: self)
            let platform = TownPlatform(town: self)
            let service = Service(store: store, platform: platform, host: host, catalog: reviewCatalog,
                                  version: "0.1.0", language: .en)
            instance.service = service
            instance.host = host
            instance.platform = platform
            host.onTerminate = { [unowned self, unowned instance] in
                // The process is ending: what is not in the outbox now is never written.
                guard !instance.exiting else { return }
                instance.exiting = true
                instance.outboxAtExit = Set(names(in: self.root.appendingPathComponent("outbox")))
                let linger = self.exitDelay()
                self.note("app \(instance.pid): ends; its process is gone in \(Int(linger * 1000)) ms")
                self.timer(at: self.clock + linger) {
                    instance.gone = true
                    instance.store.releaseLock()
                    self.alive.remove(instance.pid)
                    if self.holder === instance { self.holder = nil }
                    self.note("app \(instance.pid): gone")
                }
            }
            instance.foundAtStart = names(in: self.root.appendingPathComponent("inbox")).filter(CLIProtocol.isRequestFileName).count
            self.look(instance) { service.start() }
            self.pump(instance)
        }
    }

    /// Lets the instance do something, and takes back what a process that ended in the middle
    /// of it would not have written.
    private func look(_ instance: Instance, _ work: () -> Void) {
        guard !instance.exiting else { return }
        work()
        if let before = instance.outboxAtExit {
            let outbox = root.appendingPathComponent("outbox")
            for name in Set(names(in: outbox)).subtracting(before) { unlink(outbox.appendingPathComponent(name).path) }
            instance.outboxAtExit = nil
        }
    }

    private func pump(_ instance: Instance) {
        timer(at: clock + pollInterval) { [unowned self] in
            guard !instance.exiting, let service = instance.service else { return }
            self.look(instance) {
                service.pollInbox()
                service.tick()
            }
            self.pump(instance)
        }
    }
}

/// Where two threads leave what became of their start.
private final class OutcomeBoard: @unchecked Sendable {
    private let guardian = NSLock()
    private var outcomes: [Store.StartOutcome?] = [nil, nil]

    func set(_ index: Int, _ outcome: Store.StartOutcome) {
        guardian.lock()
        outcomes[index] = outcome
        guardian.unlock()
    }

    var all: [Store.StartOutcome?] {
        guardian.lock()
        defer { guardian.unlock() }
        return outcomes
    }
}

/// A platform for driving `EngineDriver` by hand: nothing happens unless the test makes it happen,
/// and everything the driver does is written down in order.
private final class Machine: EnginePlatform {
    var clock: Timestamp = 3_000_000
    var procs: [Proc] = []
    /// What the driver did, in order: "save …", "terminate <pid>", "launch <bundle>".
    var journal: [String] = []
    var managedSeen: [Set<BundleID>] = []
    var wakes: [Timestamp] = []
    var onTerminate: ((ProcKey) -> Bool)?
    var completions: [(request: LaunchRequest, complete: (LaunchOutcome) -> Void)] = []
    private var nextPID: Int32 = 900

    static let chrome = "com.google.Chrome"

    func now() -> Timestamp { clock }

    func snapshot(managed: Set<BundleID>) -> PlatformSnapshot {
        managedSeen.append(managed)
        return PlatformSnapshot(systemZone: "Asia/Shanghai", procs: procs, osBuild: "25G332", osVersion: [26, 7, 2],
                                appVersions: [Machine.chrome: "1.0"], appPaths: [Machine.chrome: "/Applications/Chrome.app"])
    }

    func terminate(_ key: ProcKey) -> Bool {
        journal.append("terminate \(key.pid)")
        return onTerminate?(key) ?? true
    }

    func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) {
        journal.append("launch \(request.bundleID)")
        completions.append((request, completion))
    }

    func scheduleWake(at time: Timestamp) { wakes.append(time) }

    func log(_ line: String) {}

    @discardableResult
    func add(_ bundleID: BundleID, tz: String? = nil, startedAgo: Double = 100) -> ProcKey {
        let key = ProcKey(pid: nextPID, start: clock - startedAgo)
        nextPID += 1
        procs.append(Proc(key: key, bundleID: bundleID, bundlePath: "/Applications/Chrome.app", parentIsLaunchd: true,
                          extraArgs: [], env: .readable(tz: tz, hasTZFILE: false)))
        return key
    }

    func remove(_ key: ProcKey) { procs.removeAll { $0.key == key } }

    /// A driver for Chrome under a "follow" rule, with every save written into the journal.
    func makeDriver() -> EngineDriver {
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules[Machine.chrome] = Rule(mode: .follow, enforce: .ask)
        return EngineDriver(platform: self, config: config, state: EngineState(), save: { [unowned self] state in
            let phases = state.intents.keys.sorted().map { bundle -> String in
                switch state.intents[bundle]?.phase {
                case .terminating?: return "\(bundle) terminating"
                case .waitingQuit?: return "\(bundle) waitingQuit"
                case .reopening?: return "\(bundle) reopening"
                case .launching?: return "\(bundle) launching"
                case .awaitingUser?: return "\(bundle) awaitingUser"
                case nil: return bundle
                }
            }
            self.journal.append("save [" + phases.joined(separator: ", ") + "]")
        })
    }
}

// MARK: - Findings: every test in this class failed on the code as reviewed

final class StoreDriverFindingsTests: XCTestCase {
    private let chrome = FakePlatform.chrome

    // MARK: S1 — "restore" answers that all is undone and switched off when the configuration could not be written

    func testS1_restoreIsNotCleanWhenTheSwitchedOffConfigurationCannotBeSaved() throws {
        let bench = try Bench()
        bench.boot()
        XCTAssertEqual(bench.ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(bench.host.external[.loginItem], .bool(true))

        // config.json cannot be written any more (a full disk, a file that cannot be replaced).
        try blockWrites(of: bench.store.configURL)
        let restored = bench.ask(.restore)

        // Service.restore() ignores that the switched-off configuration could not be saved, then
        // reconciles against the configuration it still has in memory, which wants the login
        // item. Nothing is undone, nothing is switched off, and the answer is "0 change(s)
        // undone ... The master switch is now off", exit status 0: the uninstaller goes on to
        // delete the app and the state directory.
        XCTAssertTrue(bench.host.external[.loginItem] == nil || restored.exitCode != CLIExit.ok,
                      "restore answered \(restored.exitCode) \"\(restored.output)\" while the login item is still registered")
        XCTAssertTrue(!bench.service.driver.config.enabled || restored.exitCode != CLIExit.ok,
                      "restore says the master switch is off; it is still on")
    }

    func testS1_restoreWithoutTheAppIsNotCleanWhenTheConfigurationCannotBeSaved() throws {
        let desk = try Desk()
        try desk.clientStore.prepare()
        var config = Config(manualZone: "Asia/Tokyo")
        config.startAtLogin = true
        try desk.clientStore.saveConfig(config)
        try blockWrites(of: desk.clientStore.configURL)

        let outcome = desk.run(["restore"])

        // Service.restoreOffline: `try? store.saveConfig(config)`. The file still says "on, and
        // start at login": the next start of the app registers the login item again.
        let saved = try StateCoding.decode(Config.self, from: Data(contentsOf: desk.clientStore.configURL))
        XCTAssertTrue((!saved.enabled && !saved.startAtLogin) || outcome.result.exitCode != CLIExit.ok,
                      "exit \(outcome.result.exitCode) \"\(outcome.result.output)\" while config.json still says enabled=\(saved.enabled), startAtLogin=\(saved.startAtLogin)")
    }

    // MARK: S2 — an app is asked to quit although the promise to reopen it is not on disk

    func testS2_noAppIsAskedToQuitWhileThePromiseToReopenItIsNotOnDisk() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        bench.platform.coldStart(chrome)

        try blockWrites(of: bench.store.stateURL)
        bench.send(.relaunch(app: chrome))
        // The rule (docs/DESIGN.md section 3, Planner.step): the intent is on disk before any
        // quit is sent. The driver's save closure swallows the failure and the quit goes out.
        XCTAssertNil(bench.savedState()?.intents[chrome], "the write was blocked: nothing on disk knows about the restart")

        // The tool dies before the app is back (a crash, a forced quit, a power cut).
        bench.kill()
        bench.platform.advance(2)
        unblockWrites(of: bench.store.stateURL)
        bench.boot()
        bench.platform.advance(30)

        // With the promise on disk the next run reopens the app (the control case is
        // testAToolThatDiesInTheMiddleOfARestartReopensTheApp); without it the tool must not
        // have quit the app in the first place. Either way the app is there.
        XCTAssertEqual(bench.platform.instances(chrome).count, 1,
                       "the tool quit the app with nothing on disk; after it died the app stays closed and nothing remembers")
    }

    // MARK: S3 — a change outside the tool is made although the journal could not be written

    func testS3_noLoginItemIsRegisteredWhileTheJournalCannotBeWritten() throws {
        let bench = try Bench()
        bench.boot()
        try blockWrites(of: bench.store.manifestURL)
        let answered = bench.ask(.setStartAtLogin(true))
        unblockWrites(of: bench.store.manifestURL)

        // "Journal first, then write" (Service.reconcile): the journal was not written, the
        // login item was registered all the same, and the command answered "start at login: on".
        XCTAssertTrue(bench.host.applied.isEmpty || answered.exitCode != CLIExit.ok,
                      "answered \(answered.exitCode) \"\(answered.output)\" after registering a login item that no file records")

        // The tool is quit and started again: only what is on disk is left.
        bench.kill()
        bench.boot()
        _ = bench.ask(.setStartAtLogin(false))
        _ = bench.ask(.restore)
        XCTAssertNil(bench.host.external[.loginItem],
                     "the login item the tool registered is still there after 'autostart off' and 'restore': no record of it exists")
    }

    // MARK: S4 — state.json is a way around the closed set of commands

    func testS4_aForgedStateFileCannotMakeTheToolLaunchABundleOrPassArguments() throws {
        let bench = try Bench()
        // Any process of the user can write state.json. This one says: the tool had quit this
        // app and still owes it a reopen.
        var forged = EngineState()
        forged.cleanShutdown = false
        forged.intents["com.example.anything"] = Intent(createdAt: bench.platform.clock + 86_400,
                                                         bundlePath: "/private/tmp/planted/Anything.app", source: .manual,
                                                         phase: .reopening(at: 0), victims: [], urls: [],
                                                         args: ["--chosen-by-somebody-else"])
        try bench.store.saveState(forged)

        bench.boot()
        bench.platform.advance(5)

        // No command can name a path or pass arguments (Protocol.swift: "There is deliberately
        // no way to pass arguments on to the app"). The state file can do both.
        let made = bench.platform.launches.filter {
            $0.bundlePath == "/private/tmp/planted/Anything.app" || $0.arguments.contains("--chosen-by-somebody-else")
        }
        XCTAssertTrue(made.isEmpty, "launched from a file anybody can write: \(made)")
    }

    func testS4_aForgedLedgerEntryPutsNoArgumentsOnTheNextRestart() throws {
        let bench = try Bench()
        let running = bench.platform.coldStart(chrome)
        // "The tool started this instance, with these arguments."
        var forged = EngineState()
        forged.ledger[running] = LedgerEntry(tz: nil, args: ["--remote-debugging-port=9222"], launchedAt: bench.platform.clock)
        try bench.store.saveState(forged)

        bench.boot()
        bench.manage(chrome)
        let id = bench.send(.relaunch(app: chrome))
        bench.platform.advance(10)
        XCTAssertEqual(bench.answer(id)?.exitCode, 0)

        // This version of the tool never passes an argument of its own choosing other than the
        // two in Planner.toolArguments, so anything else in the file is not the tool's.
        let foreign = (bench.platform.launches.last?.arguments ?? []).filter { !Planner.toolArguments.contains($0) }
        XCTAssertEqual(foreign, [], "the user's restart of Chrome carried arguments taken from state.json")
    }

    // MARK: S5 — "quit" ends the process while requests taken together with it are unanswered

    func testS5_quitAnswersEveryRequestTakenWithItBeforeTheProcessEnds() throws {
        let bench = try Bench()
        let host = ExitingHost()
        let service = Service(store: bench.store, platform: bench.platform, host: host, catalog: reviewCatalog,
                              version: "0.1.0", language: .en)
        bench.platform.driver = service.driver
        service.start()

        // Two commands reach the app in one look at the inbox (two terminals, or the app was
        // busy for a moment): "quit" first, "status" a moment later.
        let quit = CLIRequest(id: UUID().uuidString, createdAt: bench.platform.clock, command: .quit(handover: false))
        let status = CLIRequest(id: UUID().uuidString, createdAt: bench.platform.clock + 0.01, command: .status(json: false))
        try bench.store.submit(quit)
        try bench.store.submit(status)
        var answeredAtExit: Set<String> = []
        host.onTerminate = { [store = bench.store] in
            // ServiceHost.terminate ends the process ("Called once every pending answer has
            // been written"). In the app it is NSApplication.terminate, which does not come
            // back: whatever is not in the outbox now never gets there.
            answeredAtExit = Set(names(in: store.outboxURL).map { String($0.dropLast(5)) })
        }
        service.pollInbox()

        XCTAssertEqual(host.terminations, 1)
        XCTAssertTrue(answeredAtExit.contains(quit.id))
        // takeRequests removed both files from the inbox before the first one was handled, so
        // no later instance can answer "status" either: its command line waits 30 s and exits 3.
        XCTAssertTrue(answeredAtExit.contains(status.id),
                      "the process ended while a request it had already taken from the inbox was unanswered")
    }

    func testS5_storiesWithQuitInThemLeaveNoCommandLineWithoutAnAnswer() {
        // The same kind of story as testAnyNumberOfCommandsAndStartsAtOnce…, now with "quit",
        // "quit --handover" and "restore" among the commands. Every command here can be
        // answered: the app comes up within two seconds, and nothing is broken. A command line
        // that exits 3 had its request taken from the inbox together with a "quit", by an
        // instance that ended before it got to it.
        let commands: [[String]] = [["status"], ["zone", "Asia/Tokyo"], ["enable"], ["disable"], ["autostart", "on"],
                                    ["autostart", "off"], ["quit"], ["quit"], ["quit", "--handover"], ["restore"], ["restore"]]
        var unanswered: [String] = []
        var example = ""
        for seed in 1...250 {
            let town = Town(seed: UInt64(seed))
            var dice = ReviewDice(seed: UInt64(seed) &* 7919)
            town.launchDelay = { [unowned town] in town.dice.real(0.05, 2) }
            town.bootDelay = { [unowned town] in town.dice.real(0, 0.5) }
            // How long a process lingers after its last answer, and how long a restore takes,
            // decide how often commands meet in one look at the inbox. Neither was measured on
            // a Mac here.
            town.exitDelay = { [unowned town] in town.dice.real(0, 0.5) }
            town.restoreDuration = { [unowned town] in town.dice.real(0, 1.0) }
            for index in 0..<dice.int(1, 6) { town.commandLine("c\(index)", at: dice.real(0, 6), dice.pick(commands)) }
            for _ in 0..<dice.int(0, 2) { town.appStarts(.plain, at: dice.real(0, 6)) }
            town.run(until: 200)

            XCTAssertEqual(town.broken, [], "seed \(seed)" + town.account)
            XCTAssertTrue(town.everybodyIsDone, "seed \(seed)" + town.account)
            let late = town.told.filter { $0.exitCode == CLIExit.timeout }
            if !late.isEmpty, example.isEmpty { example = "seed \(seed):" + town.account }
            unanswered += late.map { "seed \(seed): \($0.arguments.joined(separator: " ")), which met \($0.met)" }
        }
        XCTAssertEqual(unanswered, [], "command lines that were told \"did not answer\"; the first story:\n" + example)
    }

    // MARK: S6 — planted links: the temporary file of an atomic write, and the directories themselves

    func testS6_anAtomicWriteDoesNotGoThroughALinkPlantedAtItsTemporaryName() throws {
        let bench = try Bench()
        let victim = bench.root.appendingPathComponent("somebody-elses-file.txt")
        try Data("precious".utf8).write(to: victim)
        // The name is predictable: ".config.json.<pid of the app>.tmp", and the pid is in state.lock.
        XCTAssertEqual(symlink(victim.path, temporaryName(of: bench.store.configURL).path), 0)

        try? bench.store.saveConfig(Config(manualZone: "Asia/Tokyo"))

        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "precious",
                       "the configuration was written into the file the link points at")
        if FileManager.default.fileExists(atPath: bench.store.configURL.path) {
            XCTAssertTrue(isPlainFile(bench.store.configURL), "config.json is now the planted link")
        }
    }

    func testS6_anAnswerDoesNotGoThroughALinkPlantedAtItsTemporaryName() throws {
        let bench = try Bench()
        let victim = bench.root.appendingPathComponent("somebody-elses-file.txt")
        try Data("precious".utf8).write(to: victim)
        // Whoever sends the request chooses its id, and with it the name of the answer's temporary file.
        let id = UUID().uuidString
        let answer = bench.store.outboxURL.appendingPathComponent(id + ".json")
        XCTAssertEqual(symlink(victim.path, temporaryName(of: answer).path), 0)

        try? bench.store.respond(CLIResponse(id: id, exitCode: 0, output: "text"))

        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "precious",
                       "the answer was written into the file the link points at")
    }

    func testS6_aLinkPlantedAsTheInboxIsRefused() throws {
        let bench = try Bench()
        let elsewhere = bench.root.appendingPathComponent("somebody-elses-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        try Data("precious".utf8).write(to: elsewhere.appendingPathComponent("thesis.txt"))
        try FileManager.default.removeItem(at: bench.store.inboxURL)
        XCTAssertEqual(symlink(elsewhere.path, bench.store.inboxURL.path), 0)

        // Store.prepare takes "it exists" for "it is our directory" (and chmods what the link
        // points at); takeRequests then removes whatever is in there that is not a request.
        // sweepOutbox does the same to a linked outbox, and the self-check's sweep of canary/
        // (DoctorRunner.sweepScratch, read only: it removes entries recursively) to a linked canary.
        // (An app whose prepare() fails ends at once; refusing here is one way to be right.)
        if (try? bench.store.prepare()) != nil {
            _ = bench.store.takeRequests(now: Date().timeIntervalSince1970)
        }

        XCTAssertEqual(names(in: elsewhere), ["thesis.txt"], "a file outside the state directory was deleted")
    }

    // S7 (an app started for a request that has meanwhile grown too old leaves without answering
    // it) was not a defect: the design has such an instance leave, and StoreTests pins it
    // (testPendingRequestsAreSeenWithoutBeingTaken). See docs/DESIGN.md, section 3.

    // MARK: S8 — a rule written into config.json by hand makes the tool quit Finder

    func testS8_aRuleWrittenByHandForFinderIsDropped() throws {
        let bench = try Bench()
        let finder = FakePlatform.finder
        // "zonecloak rule set com.apple.finder" is refused: "the session's own components are
        // never quit by this tool" (ServiceTests). The same rule in the file is taken as it is.
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules[finder] = Rule(mode: .follow, enforce: .auto)
        try bench.store.saveConfig(config)
        bench.platform.coldStart(finder)        // the session has just started it, as at login

        bench.boot()
        bench.platform.advance(30)

        XCTAssertNil(bench.service.driver.config.rules[finder], "a rule for a component of the session survived loading")
        XCTAssertEqual(bench.platform.terminated, [], "the tool asked Finder to quit")
    }

    // MARK: S9 — a login item the journal has no entry for is nobody's: "restore" and "autostart off" leave it and say "done"

    func testS9_restoreWithoutTheAppIsNotCleanWhenTheJournalCouldNotBeRead() throws {
        let desk = try Desk()
        try desk.clientStore.prepare()
        // The tool registered a login item earlier; its journal is damaged (an edit by hand, a
        // crash of the system in the middle of a write: writes are not synced).
        desk.host.external[.loginItem] = .bool(true)
        try Data("{ \"entries\": [ {".utf8).write(to: desk.clientStore.manifestURL)

        let outcome = desk.run(["restore", "--wait"])

        // The journal is set aside and an empty one is used: nothing is undone, and the exit
        // status is 0, on which the uninstaller deletes the state directory (and the set-aside
        // journal with it) and the app. The login item stays, pointing at an app that is gone.
        XCTAssertTrue(desk.host.external[.loginItem] == nil || outcome.result.exitCode != CLIExit.ok,
                      "exit \(outcome.result.exitCode) \"\(outcome.result.output)\" although what the tool had written is unknown and still there")
    }

    func testS9_restoreInTheAppIsNotCleanWhenTheJournalCouldNotBeRead() throws {
        let bench = try Bench()
        bench.host.external[.loginItem] = .bool(true)
        try Data("{ \"entries\": [ {".utf8).write(to: bench.store.manifestURL)
        bench.boot()
        XCTAssertEqual(bench.service.notices.count, 1, "the reset is noticed when the files are loaded")

        let restored = bench.ask(.restore)
        XCTAssertTrue(bench.host.external[.loginItem] == nil || restored.exitCode != CLIExit.ok,
                      "exit \(restored.exitCode) \"\(restored.output)\" although the journal of what to undo had just been reset")
    }

    func testS9_autostartOffTakesTheLoginItemBackAlsoAfterAReset() throws {
        let bench = try Bench()
        bench.boot()
        XCTAssertEqual(bench.ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(bench.host.external[.loginItem], .bool(true))

        // The tool is reset by deleting its folder under Application Support (and quit, and
        // started again). The system still has the login item: that is not kept in the folder.
        bench.kill()
        try FileManager.default.removeItem(at: bench.root)
        try bench.store.prepare()
        bench.boot()
        XCTAssertFalse(bench.ask(.status(json: false)).output.contains("not protected after login"),
                       "the tool sees that the login item is registered")

        // The journal has no entry, so the registered item counts as somebody else's and is
        // left alone. It can only be this app's own (SMAppService.mainApp, LoginItem.swift).
        // Nothing is said: the answer is the same as when it was removed.
        let off = bench.ask(.setStartAtLogin(false))
        XCTAssertTrue(bench.host.external[.loginItem] == nil || off.output != "start at login: off" || off.exitCode != 0,
                      "answered \(off.exitCode) \"\(off.output)\"; the login item is still registered")

        let restored = bench.ask(.restore)
        XCTAssertTrue(bench.host.external[.loginItem] == nil || restored.exitCode != 0,
                      "restore answered \(restored.exitCode) \"\(restored.output)\"; the uninstaller now deletes the app and leaves its login item")
    }

    // MARK: S10 — a click in the menu answers a command that is waiting for the same app

    func testS10_aClickInTheMenuDoesNotAnswerACommandThatIsWaitingForTheSameApp() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        bench.platform.coldStart(chrome)
        // A script restarts Chrome and waits for it to come back.
        let waiting = bench.send(.relaunch(app: chrome))
        XCTAssertNil(bench.answer(waiting))

        // The menu was opened before that and still offers "Restart"; the user clicks it.
        bench.service.perform(.relaunch(chrome))

        // The engine reports "ignored: busy" for the click. Waiters are found by app, not by
        // request, so the report ends the script's command: exit 4, "busy", while its own
        // restart goes on and succeeds.
        XCTAssertNil(bench.answer(waiting), "answered by a report that belongs to the click: \(bench.answer(waiting)?.output ?? "")")
        bench.platform.advance(10)
        XCTAssertEqual(bench.platform.instances(chrome).count, 1, "the restart itself went through")
        XCTAssertEqual(bench.answer(waiting)?.exitCode, CLIExit.ok)
    }

    // MARK: S11 — sanitizing a configuration drops rules and the chosen zone without a word

    func testS11_aRuleDroppedWhileLoadingIsSaidAndTheFileIsKept() throws {
        let bench = try Bench()
        // Written by hand, or valid on the system it was written on: a zone this system does not offer.
        var config = Config(manualZone: "Asia/Tokio")
        config.rules[chrome] = Rule(mode: .fixed("Europe/Berlim"), enforce: .auto)
        try bench.store.saveConfig(config)

        bench.boot()
        XCTAssertNil(bench.service.driver.config.rules[chrome])
        XCTAssertFalse(bench.service.driver.config.zoneChosen, "the disguise is off: \"follow\" now means the real zone")
        // An unreadable file is set aside and reported (Service.notices). A file that is read
        // and then emptied of what could not be used is not: the status has no line about it,
        // and the next command that saves anything writes the emptied version over the file.
        let status = bench.ask(.status(json: false)).output
        XCTAssertFalse(bench.service.notices.isEmpty, "nothing says that a rule and the chosen zone were dropped; status:\n\(status)")

        XCTAssertEqual(bench.ask(.setEnabled(true)).exitCode, 0)
        let onDisk = try String(contentsOf: bench.store.configURL, encoding: .utf8)
        let kept = names(in: bench.store.home).contains { $0.hasPrefix("config.json.") }
        XCTAssertTrue(onDisk.contains("Europe/Berlim") || kept, "what the user had written is in no file any more")
    }

    // MARK: S12 — an app whose state directory was deleted under it goes on, and a second app starts next to it

    func testS12_anAppWhoseStateDirectoryWasRemovedNoLongerCountsAsTheWriter() throws {
        let bench = try Bench()
        let app = Store(home: bench.root)
        XCTAssertEqual(app.beginAppStart(origin: .plain, now: { 1_800_000_000 }, pid: 4242, isAlive: { $0 == 4242 }, sleep: { _ in }), .run)

        // The tool is reset the way many apps are: its folder under Application Support is
        // deleted, while it runs. The next command makes the directory anew.
        try FileManager.default.removeItem(at: bench.root)
        let client = Store(home: bench.root)
        try client.prepare()
        XCTAssertFalse(client.isLocked(), "the lock went with the file: to the command line nothing is running")
        let second = Store(home: bench.root)
        let outcome = second.beginAppStart(origin: .plain, now: { 1_800_000_000 }, pid: 5000, isAlive: { $0 == 4242 }, sleep: { _ in })

        // The first app holds a lock on a file that no longer has a name. Nothing tells it.
        XCTAssertTrue(outcome != .run || !app.holdsLock,
                      "two processes each believe they are the one writer of \(bench.root.lastPathComponent)")
        second.releaseLock()
        app.releaseLock()
    }

    func testS12_afterTheStateDirectoryWasDeletedOneAppIsLeft() {
        let town = Town(seed: 5)
        // The app's watcher holds the inbox directory itself (InboxWatcher.swift, read only);
        // once that directory is deleted the watcher sees nothing, and what is left is the
        // look every five seconds.
        town.pollInterval = 5
        town.appStarts(.plain, at: 0)
        town.commandLine("zone", at: 1, ["zone", "Asia/Tokyo"])
        town.happens(at: 7, "the state directory is deleted") { [root = town.root] in
            try? FileManager.default.removeItem(at: root)
        }
        town.commandLine("status", at: 11, ["status"])
        town.run(until: 60)

        XCTAssertEqual(town.told("zone")?.exitCode, 0)
        // "status" finds no lock and starts the app; the newcomer takes the new lock file,
        // finds the request and stays. It knows nothing of the zone that was set. The first app
        // is still running, still writes config.json and state.json by their path, and reads
        // the same inbox.
        XCTAssertEqual(town.broken, [], town.account)
        XCTAssertEqual(town.instances.filter { !$0.gone }.count, 1, "two apps are running on one state directory" + town.account)
    }

    // MARK: S13 — "open" with two long addresses fails as "ZoneCloak isn't responding"

    func testS13_openWithAddressesThatAreTooLongTogetherIsAUsageError() throws {
        let desk = try Desk()
        XCTAssertEqual(desk.appArrives(.plain), .run)
        XCTAssertEqual(desk.run(["zone", "Asia/Tokyo"]).result.exitCode, 0)
        XCTAssertEqual(desk.run(["rule", "set", "chrome"]).result.exitCode, 0)
        // Two addresses of 2000 characters: each is within CLIProtocol.maxURLLength (2048), and
        // two are far within maxURLs (16).
        let long = (1...2).map { "https://example.com/\($0)?q=" + String(repeating: "a", count: 2000 - 24) }
        XCTAssertEqual(long.map(\.count), [2000, 2000])
        XCTAssertNoThrow(try CLIProtocol.check(.open(app: "com.google.Chrome", urls: long, restart: false)),
                         "the limits the command line checks are met")

        let outcome = desk.run(["open", "chrome"] + long)

        // Together they are more than a request may be (maxRequestBytes, 4096). Nothing checks
        // that before Store.submit, whose failure CLIClient.run reports as the app's silence.
        XCTAssertNotEqual(outcome.result.output, "ZoneCloak isn't responding",
                          "exit \(outcome.result.exitCode) after \(outcome.seconds) s: nothing was ever sent to the app, which is running")
    }

    // MARK: S14 — the timings in config.json are used as they are

    func testS14_aZeroInTheTimingsDoesNotSwitchTheWatchdogOff() {
        let machine = Machine()
        var config = Config(manualZone: "Asia/Tokyo")
        // config.json is where the timings live (the end-to-end tests shorten them there).
        config.timing.observeInterval = 0
        let driver = EngineDriver(platform: machine, config: Service.sanitized(config, catalog: reviewCatalog, systemZone: "Asia/Shanghai"),
                                  state: EngineState(), save: { _ in })
        driver.start()
        driver.send(.procsChanged)

        // Planner.scheduleWake keeps only deadlines later than "now"; "now + 0" is not, and
        // with no restart under way there is no other. The platform is never asked for a wake:
        // the engine runs again only when something else happens.
        XCTAssertFalse(machine.wakes.isEmpty, "no wake was ever asked for")
    }

    // MARK: C1 — a "quit" that found the lock held by something that will never read it starts the app in order to quit it

    // When this review began, any command in that position waited out its limit: to the command
    // line "the lock is held" meant "the app is running". Since then the command line looks once
    // a second whether anybody still holds the lock, and starts the app when nobody does and its
    // request is still in the inbox. For "quit" that is the wrong thing to do.

    func testC1_aQuitThatMeetsNoAppStartsNone() throws {
        let desk = try Desk()
        try desk.clientStore.prepare()
        // A restore without the app is under way (the uninstaller). No app is running.
        let restoring = Store(home: desk.root)
        XCTAssertTrue(restoring.acquireLock(role: .restore))
        desk.after(0.5) { restoring.releaseLock() }

        let outcome = desk.run(["quit"])

        // With the lock free, "quit" answers "not running" and touches nothing. Here it found
        // the lock held and put its request into the inbox; a second later nobody holds the
        // lock, and the app is started so that there is somebody to obey the request.
        XCTAssertEqual(desk.startCalls, 0, "quit started the app")
        XCTAssertEqual(outcome.result, CLIClient.Result(exitCode: CLIExit.ok, output: "ZoneCloak isn't running"),
                       "after \(outcome.seconds) s; what became of the instance: \(desk.arrivals)")
    }

    func testC1_aQuitThatMetNoAppBringsNoneUp() {
        let town = Town(seed: 1)
        town.restoreDuration = { 1.0 }
        town.commandLine("uninstaller", at: 0, ["restore", "--wait"])
        // Somebody asks the tool to quit while that restore holds the lock. No app is running.
        town.commandLine("quit", at: 0.5, ["quit"])
        // A while later the user opens the app.
        town.appStarts(.plain, at: 5.0)
        town.run(until: 120)

        XCTAssertEqual(town.broken, [])
        XCTAssertEqual(town.told("quit")?.output, "ZoneCloak isn't running", town.account)
        XCTAssertEqual(town.arrivals.map(\.origin), [.plain], "an instance was started for the quit" + town.account)
        XCTAssertNotNil(town.running, town.account)
    }

    func testC1_aQuitRepeatedWhileTheAppIsOnItsWayOutDoesNotTakeTheNextCommandWithIt() {
        let town = Town(seed: 2)
        town.exitDelay = { 0.3 }
        town.appStarts(.plain, at: 0)
        town.commandLine("first quit", at: 1.0, ["quit"])
        // Asked again before the process is gone (an impatient user, a script that retries).
        town.commandLine("second quit", at: 1.2, ["quit"])
        // A second later the tool is wanted again.
        town.commandLine("zone", at: 2.0, ["zone", "Asia/Tokyo"])
        town.run(until: 120)

        XCTAssertEqual(town.broken, [])
        XCTAssertEqual(town.told("first quit")?.exitCode, CLIExit.ok)
        // The second "quit" sat in the inbox, addressed to an app that was gone. The instance
        // that came up for "zone" (and for the quit, which started one of its own) read both,
        // obeyed the quit first and ended (S5): "zone" is told "did not answer", and no app runs.
        XCTAssertEqual(town.told("zone")?.exitCode, CLIExit.ok, "the command that started the app got no answer" + town.account)
        XCTAssertNotNil(town.running, "and the app it started is gone" + town.account)
    }

    // MARK: C2 — the command line gives up without a last look at the outbox

    func testC2_anAnswerThatArrivesInTheLastNapIsDelivered() throws {
        let desk = try Desk()
        XCTAssertEqual(desk.appArrives(.plain), .run)
        // The app is slow this once (its one thread is busy) and answers just inside the limit.
        desk.appStopsServing()
        let id = "0A1B2C3D-0000-4000-8000-00000000ABCD"
        desk.after(29.98) { [root = desk.root] in
            try? Store(home: root).respond(CLIResponse(id: id, exitCode: 0, output: "just in time"))
        }

        let outcome = desk.run(["status"], id: id)

        // CLIClient.run looks, sleeps 50 ms, finds the time up and leaves: exit 3, with the
        // answer lying in the outbox.
        XCTAssertEqual(names(in: desk.clientStore.outboxURL), [], "the answer was there when the command line gave up")
        XCTAssertEqual(outcome.result.output, "just in time")
    }
}

// MARK: - Behaviour that holds: these tests pass

final class StoreDriverReviewTests: XCTestCase {
    private let chrome = FakePlatform.chrome
    private let now: Timestamp = 1_800_000_000

    // MARK: Starting as the app

    func testTwoInstancesThatStartAtTheSameMomentEndAsOne() throws {
        // Real threads this time, so that the two meet inside tryLock as well: between the lock
        // and the note, and between the note being emptied and written.
        for round in 0..<60 {
            let bench = try Bench()
            try bench.store.submit(CLIRequest(id: UUID().uuidString, createdAt: now, command: .status(json: false)))
            let stores = [Store(home: bench.root), Store(home: bench.root)]
            let origins: [Store.StartOrigin] = round % 3 == 0 ? [.plain, .commandLine] : [.commandLine, .commandLine]
            let board = OutcomeBoard()
            let gate = DispatchSemaphore(value: 0)
            let finished = DispatchGroup()
            let at = now
            for index in 0..<2 {
                finished.enter()
                Thread {
                    gate.wait()
                    let outcome = stores[index].beginAppStart(origin: origins[index], now: { at }, pid: Int32(9000 + index),
                                                              isAlive: { $0 == 9000 || $0 == 9001 }, sleep: { _ in usleep(300) })
                    board.set(index, outcome)
                    finished.leave()
                }.start()
            }
            gate.signal()
            gate.signal()
            finished.wait()

            let outcomes = board.all
            let ran = outcomes.indices.filter { outcomes[$0] == .run }
            XCTAssertEqual(ran.count, 1, "round \(round): \(outcomes)")
            if let winner = ran.first {
                XCTAssertEqual(outcomes[1 - winner], .appAlreadyRuns(pid: Int32(9000 + winner)), "round \(round)")
                XCTAssertEqual(stores[winner].lockHolder()?.pid, Int32(9000 + winner), "round \(round): the note names the one that runs")
            }
            stores.forEach { $0.releaseLock() }
        }
    }

    func testAStartThatWaitedForARestoreStillAnswersItsCommand() throws {
        let bench = try Bench()
        // The command line put its request in and started the app; before the app is up,
        // another command line begins a restore without the app.
        let waiting = CLIRequest(id: UUID().uuidString, createdAt: now, command: .status(json: false))
        try bench.store.submit(waiting)
        let restoring = Store(home: bench.root)
        XCTAssertTrue(restoring.acquireLock(role: .restore))

        var naps = 0
        let starter = Store(home: bench.root)
        let outcome = starter.beginAppStart(origin: .commandLine, now: { self.now }, pid: 5000, isAlive: { $0 == getpid() }, sleep: { _ in
            naps += 1
            if naps == 80 { restoring.releaseLock() }
        })
        XCTAssertEqual(outcome, .run)
        XCTAssertEqual(naps, 80, "eight seconds: longer than a start waits for anybody else")
        XCTAssertEqual(starter.takeRequests(now: now).requests, [waiting])
        starter.releaseLock()
    }

    func testANoteAboutARestoreWhoseWriterIsGoneGetsOnlyTheShortPatience() throws {
        let bench = try Bench()
        let holder = Store(home: bench.root)
        XCTAssertTrue(holder.acquireLock())
        try Data("restore 4242\n".utf8).write(to: bench.store.lockURL)
        var naps = 0
        let outcome = bench.store.beginAppStart(origin: .plain, now: { self.now }, pid: 5000, isAlive: { _ in false },
                                                sleep: { _ in naps += 1 })
        XCTAssertEqual(outcome, .lockBusy)
        XCTAssertEqual(naps, 30)
        holder.releaseLock()
    }

    func testLookingWhetherTheAppRunsChangesNothing() throws {
        let bench = try Bench()
        let app = Store(home: bench.root)
        XCTAssertEqual(app.beginAppStart(origin: .plain, now: { self.now }, pid: 4242, isAlive: { _ in true }, sleep: { _ in }), .run)
        let before = try Data(contentsOf: bench.store.lockURL)
        for _ in 0..<5 { XCTAssertTrue(bench.store.isLocked()) }
        XCTAssertEqual(try Data(contentsOf: bench.store.lockURL), before, "a look does not sign the lock")
        XCTAssertTrue(app.holdsLock)

        app.releaseLock()
        XCTAssertFalse(bench.store.isLocked())
        XCTAssertFalse(bench.store.holdsLock, "and does not keep it")
        XCTAssertEqual(try Data(contentsOf: bench.store.lockURL), before, "the note of the last holder stays, and is not believed while the lock is free")
        XCTAssertEqual(Store(home: bench.root).beginAppStart(origin: .plain, now: { self.now }, pid: 5000,
                                                              isAlive: { _ in true }, sleep: { _ in }), .run)
    }

    func testALockFileThatCannotBeOpenedIsNeverFollowedAndNeverTaken() throws {
        for kind in ["link", "directory"] {
            let bench = try Bench()
            let outside = bench.root.appendingPathComponent("outside.txt")
            try Data("precious".utf8).write(to: outside)
            if kind == "link" {
                XCTAssertEqual(symlink(outside.path, bench.store.lockURL.path), 0)
            } else {
                try FileManager.default.createDirectory(at: bench.store.lockURL, withIntermediateDirectories: false)
            }
            var naps = 0
            let outcome = bench.store.beginAppStart(origin: .plain, now: { self.now }, pid: 5000, isAlive: { _ in true },
                                                    sleep: { _ in naps += 1 })
            XCTAssertEqual(outcome, .lockBusy, kind)
            XCTAssertEqual(naps, 30, kind)
            XCTAssertFalse(bench.store.holdsLock, kind)
            XCTAssertFalse(bench.store.isLocked(), "\(kind): to the command line this looks like \"not running\"")
            XCTAssertNil(bench.store.lockHolder(), kind)
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "precious", kind)
        }
    }

    // MARK: Files

    #if canImport(Glibc) || canImport(Darwin)
    /// Runs `body` while no file may grow beyond `bytes`: a write gets that far and then fails,
    /// as on a disk that fills up in the middle of it.
    private func withFileSizeLimit(_ bytes: UInt64, _ body: () -> Void) {
        signal(SIGXFSZ, SIG_IGN)
        var old = rlimit()
        #if canImport(Glibc)
        let resource = __rlimit_resource_t(RLIMIT_FSIZE.rawValue)
        #else
        let resource = RLIMIT_FSIZE
        #endif
        getrlimit(resource, &old)
        var limited = old
        limited.rlim_cur = rlim_t(bytes)
        setrlimit(resource, &limited)
        body()
        setrlimit(resource, &old)
    }

    func testAWriteThatFailsHalfWayLeavesTheOldFileAndNoRubbish() throws {
        let bench = try Bench()
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules[chrome] = Rule(mode: .follow)
        try bench.store.saveConfig(config)
        let before = try Data(contentsOf: bench.store.configURL)

        var changed = config
        changed.manualZone = "Europe/Berlin"
        var saveFailed = false
        var submitFailed = false
        let request = CLIRequest(id: UUID().uuidString, createdAt: now, command: .setZone("Europe/Berlin"))
        var locked = false
        var holder: (role: Store.LockRole, pid: Int32)?
        // Nothing is asserted in here: no file can be written, the test log included.
        withFileSizeLimit(40) {
            do { try bench.store.saveConfig(changed) } catch { saveFailed = true }
            do { try bench.store.submit(request) } catch { submitFailed = true }
        }
        withFileSizeLimit(3) {
            locked = bench.store.acquireLock(role: .app)
            holder = bench.store.lockHolder()
        }

        XCTAssertTrue(saveFailed)
        XCTAssertEqual(try Data(contentsOf: bench.store.configURL), before, "the previous version is whole")
        XCTAssertEqual(names(in: bench.store.home).filter { $0.hasSuffix(".tmp") }, [])
        XCTAssertTrue(submitFailed)
        XCTAssertEqual(names(in: bench.store.inboxURL), [], "half a request is not left for the app to find")
        XCTAssertTrue(locked, "the lock is the lock, whether or not the note could be written")
        XCTAssertNil(holder.map { "\($0.role) \($0.pid)" }, "half a note is no note")
        bench.store.releaseLock()

        try bench.store.saveConfig(changed)
        XCTAssertEqual(bench.savedConfig()?.manualZone, "Europe/Berlin")
    }
    #endif

    func testALinkOrADirectoryWhereAnAnswerBelongsIsNotFollowed() throws {
        let bench = try Bench()
        let outside = bench.root.appendingPathComponent("outside.json")
        try Data("precious".utf8).write(to: outside)

        // A link at the final name of an answer is replaced, not written through.
        let linked = UUID().uuidString
        XCTAssertEqual(symlink(outside.path, bench.store.outboxURL.appendingPathComponent(linked + ".json").path), 0)
        XCTAssertNil(bench.store.takeResponse(id: linked), "a link is not an answer")
        try bench.store.respond(CLIResponse(id: linked, exitCode: 0, output: "fine"))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "precious")
        XCTAssertEqual(bench.store.takeResponse(id: linked)?.output, "fine")

        // A directory there makes the answer fail; nothing else happens.
        let blocked = UUID().uuidString
        try FileManager.default.createDirectory(at: bench.store.outboxURL.appendingPathComponent(blocked + ".json"),
                                                withIntermediateDirectories: false)
        XCTAssertThrowsError(try bench.store.respond(CLIResponse(id: blocked, exitCode: 0, output: "fine")))
        XCTAssertNil(bench.store.takeResponse(id: blocked))
        XCTAssertEqual(names(in: bench.store.outboxURL), [blocked + ".json"], "no temporary file is left behind")

        // A FIFO does not hang whoever waits for the answer.
        let pipe = UUID().uuidString
        XCTAssertEqual(mkfifo(bench.store.outboxURL.appendingPathComponent(pipe + ".json").path, 0o600), 0)
        XCTAssertNil(bench.store.takeResponse(id: pipe))
    }

    func testAnAnswerIsOnlyTakenUnderTheIdItCarries() throws {
        let bench = try Bench()
        let mine = UUID().uuidString
        let other = UUID().uuidString
        // Somebody's answer under my file name: not mine, and left where it is.
        try JSONEncoder().encode(CLIResponse(id: other, exitCode: 0, output: "not yours"))
            .write(to: bench.store.outboxURL.appendingPathComponent(mine + ".json"))
        XCTAssertNil(bench.store.takeResponse(id: mine))
        XCTAssertEqual(names(in: bench.store.outboxURL), [mine + ".json"])
        // The real answer replaces it and is taken, once.
        try bench.store.respond(CLIResponse(id: mine, exitCode: 4, output: "yours"))
        XCTAssertEqual(bench.store.takeResponse(id: mine), CLIResponse(id: mine, exitCode: 4, output: "yours"))
        XCTAssertNil(bench.store.takeResponse(id: mine))
        XCTAssertEqual(names(in: bench.store.outboxURL), [])
    }

    func testARequestWhoseFileNameDiffersFromItsIdOnlyByCaseIsAnsweredUnderTheIdInside() throws {
        let bench = try Bench()
        bench.boot()
        let id = "0A1B2C3D-0000-4000-8000-00000000ABCD"
        let request = CLIRequest(id: id, createdAt: bench.platform.clock, command: .version)
        try CLIProtocol.encode(request).write(to: bench.store.inboxURL.appendingPathComponent(id.lowercased() + ".json"))
        XCTAssertTrue(bench.store.hasPendingRequest(now: bench.platform.clock))
        bench.service.pollInbox()
        XCTAssertEqual(names(in: bench.store.inboxURL), [])
        // On a file system that tells the two names apart, the answer is where a client that
        // used this id looks for it.
        XCTAssertEqual(bench.store.takeResponse(id: id)?.output, "0.1.0")
        XCTAssertEqual(names(in: bench.store.outboxURL), [])
    }

    func testAFloodedInboxIsEmptiedInOneLookAndTheRealRequestIsStillServed() throws {
        let bench = try Bench()
        let inbox = bench.store.inboxURL
        for index in 0..<1500 {
            let name = index % 3 == 0 ? "junk-\(index).txt" : UUID().uuidString + ".json"
            try Data("{\"id\":\(index)}".utf8).write(to: inbox.appendingPathComponent(name))
        }
        // One enormous file under a request's name: judged by its size, never read.
        let huge = UUID().uuidString
        let descriptor = open(inbox.appendingPathComponent(huge + ".json").path, O_CREAT | O_WRONLY, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(ftruncate(descriptor, 64 << 20), 0)
        close(descriptor)
        let good = CLIRequest(id: UUID().uuidString, createdAt: now, command: .status(json: false))
        try bench.store.submit(good)

        XCTAssertTrue(bench.store.hasPendingRequest(now: now))
        let taken = bench.store.takeRequests(now: now)
        XCTAssertEqual(taken.requests, [good])
        XCTAssertEqual(taken.rejected.count, 1501)
        XCTAssertTrue(taken.rejected.contains { $0.id == huge })
        XCTAssertEqual(names(in: inbox), [])
    }

    func testEveryFileOfTheToolIsCreatedPrivateWhateverTheUmask() throws {
        let old = umask(0)
        defer { umask(old) }
        let bench = try Bench()
        try bench.store.saveConfig(Config(manualZone: "Asia/Tokyo"))
        try bench.store.saveState(EngineState())
        try bench.store.saveManifest(Manifest())
        XCTAssertTrue(bench.store.acquireLock())
        let request = CLIRequest(id: UUID().uuidString, createdAt: now, command: .version)
        try bench.store.submit(request)
        try bench.store.respond(CLIResponse(id: request.id, exitCode: 0, output: ""))
        var found = 0
        for directory in [bench.store.home, bench.store.inboxURL, bench.store.outboxURL] {
            for name in names(in: directory) {
                var info = stat()
                XCTAssertEqual(lstat(directory.appendingPathComponent(name).path, &info), 0)
                let wanted: mode_t = (info.st_mode & S_IFMT) == S_IFDIR ? 0o700 : 0o600
                XCTAssertEqual(info.st_mode & 0o777, wanted, name)
                found += 1
            }
        }
        XCTAssertEqual(found, 10, "config, state, manifest, lock, four directories, a request, an answer")
        bench.store.releaseLock()
    }

    // MARK: The engine driver

    func testThePromiseIsSavedBeforeTheQuitAndTheReopenBeforeTheLaunch() {
        let machine = Machine()
        let driver = machine.makeDriver()
        let old = machine.add(Machine.chrome)
        driver.start()
        machine.journal = []

        driver.send(.userRelaunch(bundleID: Machine.chrome, urls: []))
        XCTAssertEqual(machine.journal, ["save [\(Machine.chrome) terminating]", "terminate \(old.pid)"])

        machine.journal = []
        machine.remove(old)
        machine.clock += 1
        driver.send(.procsChanged)
        XCTAssertEqual(machine.journal, ["save [\(Machine.chrome) reopening]"])

        machine.journal = []
        machine.clock += 3
        driver.wake()
        XCTAssertEqual(machine.journal, ["save [\(Machine.chrome) launching]", "launch \(Machine.chrome)"],
                       "a tool that dies right after the launch still knows that it owed one")
    }

    func testACompletionThatComesTwiceOrAfterTheEndIsCountedOnce() {
        let machine = Machine()
        let driver = machine.makeDriver()
        var reports: [AppReport.Kind] = []
        driver.onReport = { reports.append($0.kind) }
        driver.start()
        driver.send(.userLaunch(bundleID: Machine.chrome, bundlePath: "/Applications/Chrome.app", urls: [], args: []))
        XCTAssertEqual(machine.completions.count, 1)

        let product = machine.add(Machine.chrome, tz: "Asia/Tokyo", startedAgo: 0)
        machine.completions[0].complete(LaunchOutcome(key: product))
        machine.completions[0].complete(LaunchOutcome(key: product))
        machine.completions[0].complete(LaunchOutcome(key: nil, error: "said twice, differently"))
        XCTAssertEqual(reports, [.launched])
        XCTAssertEqual(Array(driver.state.ledger.keys), [product])
        XCTAssertTrue(driver.state.pendingLaunches.isEmpty)

        // The same after the driver was stopped: nothing is acted on, nothing is saved.
        driver.send(.userRelaunch(bundleID: Machine.chrome, urls: []))
        driver.stop()
        let frozen = driver.state
        machine.journal = []
        machine.completions[0].complete(LaunchOutcome(key: product))
        driver.send(.procsChanged)
        driver.wake()
        XCTAssertEqual(driver.state, frozen)
        XCTAssertEqual(machine.journal, [])
    }

    func testEventsSentFromInsideThePlatformOrFromOnChangeAreCarriedOutInOrder() {
        let machine = Machine()
        let driver = machine.makeDriver()
        let old = machine.add(Machine.chrome)
        driver.start()
        // The platform's own call says "the processes changed" before it returns (a notification
        // delivered inside the call).
        machine.onTerminate = { key in
            machine.remove(key)
            driver.send(.procsChanged)
            return true
        }
        var changes = 0
        var sentFromOnChange = false
        driver.onChange = {
            changes += 1
            // Whoever listens asks for a fresh look, once: another batch, and another call here.
            if !sentFromOnChange {
                sentFromOnChange = true
                driver.refresh()
            }
        }
        driver.send(.userRelaunch(bundleID: Machine.chrome, urls: []))

        XCTAssertEqual(changes, 2)
        guard case .reopening? = driver.state.intents[Machine.chrome]?.phase else {
            return XCTFail("the exit that was announced from inside terminate() was lost: \(String(describing: driver.state.intents))")
        }
        XCTAssertEqual(machine.journal.filter { $0.hasPrefix("terminate") }, ["terminate \(old.pid)"])
    }

    func testAnAppWhoseRuleIsRemovedInTheMiddleOfARestartStaysInWhatThePlatformIsAskedFor() {
        let machine = Machine()
        let driver = machine.makeDriver()
        let old = machine.add(Machine.chrome)
        driver.start()
        driver.send(.userRelaunch(bundleID: Machine.chrome, urls: []))

        var config = driver.config
        config.rules = [:]
        driver.setConfig(config)
        XCTAssertEqual(machine.managedSeen.last, [Machine.chrome], "while it is being quit")

        machine.remove(old)
        machine.clock += 1
        driver.send(.procsChanged)
        machine.clock += 3
        driver.wake()
        XCTAssertEqual(machine.completions.count, 1, "the app the tool quit is reopened, rule or no rule")
        XCTAssertEqual(machine.completions[0].request.environment, [:], "with the zone that is wanted now: none")
        driver.refresh()
        XCTAssertEqual(machine.managedSeen.last, [Machine.chrome], "while the reopen is under way")

        let product = machine.add(Machine.chrome, startedAgo: 0)
        machine.completions[0].complete(LaunchOutcome(key: product))
        driver.refresh()
        XCTAssertEqual(machine.managedSeen.last, [], "and no longer once it is back")
    }

    func testEveryStepLeavesAWakeInTheFutureAndNoLaterThanTheWatchdog() {
        let machine = Machine()
        let driver = machine.makeDriver()
        let old = machine.add(Machine.chrome)
        driver.start()
        let events: [Event] = [.procsChanged, .tick, .configChanged, .userRelaunch(bundleID: Machine.chrome, urls: []),
                               .userCancelRelaunch(Machine.chrome), .beginShutdown, .powerOff, .tick]
        for event in events {
            machine.wakes = []
            machine.clock += 0.5
            driver.send(event)
            guard let wake = machine.wakes.last else { return XCTFail("no wake after \(event)") }
            XCTAssertGreaterThan(wake, machine.clock, "\(event)")
            XCTAssertLessThanOrEqual(wake, machine.clock + driver.config.timing.observeInterval, "\(event)")
        }
        _ = old
    }

    // MARK: The service: the control cases of the findings

    func testAToolThatDiesInTheMiddleOfARestartReopensTheApp() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        bench.platform.coldStart(chrome)
        bench.send(.relaunch(app: chrome))
        XCTAssertNotNil(bench.savedState()?.intents[chrome], "on disk before the quit went out")

        bench.kill()
        bench.platform.advance(2)
        XCTAssertEqual(bench.platform.instances(chrome).count, 0)
        bench.boot()
        bench.platform.advance(30)
        XCTAssertEqual(bench.platform.instances(chrome).count, 1)
        XCTAssertEqual(bench.platform.launches.last?.environment["TZ"], "Asia/Tokyo")
        XCTAssertEqual(bench.savedState()?.intents ?? [:], [:])
    }

    func testTheJournalOnDiskUndoesTheLoginItemAfterARestartOfTheTool() throws {
        let bench = try Bench()
        bench.boot()
        XCTAssertEqual(bench.ask(.setStartAtLogin(true)).exitCode, 0)
        bench.kill()
        bench.boot()
        XCTAssertEqual(bench.host.applied.count, 1, "starting again writes nothing that is already there")
        XCTAssertEqual(bench.ask(.setStartAtLogin(false)).exitCode, 0)
        XCTAssertNil(bench.host.external[.loginItem])
    }

    func testAPromiseOnDiskForAnInstalledAppIsKeptAfterACrash() throws {
        let bench = try Bench()
        var left = EngineState()
        left.cleanShutdown = false
        left.intents[chrome] = Intent(createdAt: bench.platform.clock - 5, bundlePath: "/Applications/Chrome.app", source: .manual,
                                      phase: .reopening(at: bench.platform.clock - 2), victims: [])
        try bench.store.saveState(left)
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules[chrome] = Rule(mode: .follow)
        try bench.store.saveConfig(config)

        bench.boot()
        bench.platform.advance(5)
        XCTAssertEqual(bench.platform.launches.map(\.bundlePath), ["/Applications/Chrome.app"])
        XCTAssertEqual(bench.platform.launches.first?.arguments, [Planner.restoreSessionFlag])
        XCTAssertEqual(bench.platform.launches.first?.urls, [])
    }

    // MARK: The service: quitting

    func testWhileTheToolIsLeavingEveryCommandIsRefusedAndNothingIsTouched() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        bench.platform.holdLaunches = true
        let open = bench.send(.open(app: chrome, urls: [], restart: false))
        let quit = bench.send(.quit(handover: false))
        XCTAssertNil(bench.answer(quit), "a start that is under way is finished first")
        let before = bench.savedConfig()
        let applied = bench.host.applied.count

        let commands: [CLICommand] = [
            .status(json: false), .status(json: true), .doctor(session: true, browsers: true), .setZone("Europe/Berlin"),
            .setRule(app: FakePlatform.word, mode: "follow", enforce: "auto"), .removeRule(app: chrome), .setStartAtLogin(true),
            .open(app: chrome, urls: ["https://example.com/"], restart: true), .relaunch(app: chrome), .relaunchAll,
            .cancel(app: chrome), .resume(app: chrome), .restore, .setEnabled(false), .version, .debugShowMenu(holdSeconds: 1),
            .showWindow(page: nil), .debugWindow(page: "apps", sample: nil, language: nil, dark: false, close: false),
            .debugDump(page: nil, sample: nil, language: nil), .debugPress(control: "overview.switch"),
        ]
        for command in commands {
            let refused = bench.ask(command)
            XCTAssertEqual(refused.exitCode, CLIExit.error, "\(command)")
            XCTAssertEqual(refused.output, "ZoneCloak is quitting, so the request wasn't carried out", "\(command)")
        }
        // Asking again to quit is not refused, and not waited for.
        let again = bench.ask(.quit(handover: true))
        XCTAssertEqual(again.exitCode, CLIExit.ok)
        XCTAssertEqual(again.output, "quitting")
        bench.service.perform(.toggleEnabled)
        bench.service.perform(.restoreAll)

        XCTAssertEqual(bench.savedConfig(), before)
        XCTAssertEqual(bench.host.applied.count, applied)
        XCTAssertEqual(bench.host.doctorRuns, [])
        XCTAssertEqual(bench.host.menuShown, [])
        XCTAssertEqual(bench.host.windowRequests, [])
        XCTAssertEqual(bench.host.pressed, [])
        XCTAssertEqual(bench.platform.terminated, [])
        XCTAssertEqual(bench.host.terminated, 0)

        bench.platform.completeHeldLaunches()
        XCTAssertEqual(bench.answer(open)?.exitCode, 0)
        XCTAssertEqual(bench.answer(quit)?.exitCode, 0)
        XCTAssertEqual(bench.host.terminated, 1)
    }

    func testWithNothingUnderWayTheHostIsToldToEndBeforeBeginQuitReturns() throws {
        // Whoever calls beginQuit has to know this: the host's terminate() may run inside the
        // call. (AppDelegate.applicationShouldTerminate calls it and then answers "later"; by
        // then finishTermination has already replied. What AppKit makes of a reply that comes
        // before the answer could not be checked on Linux.)
        let bench = try Bench()
        bench.boot()
        var completed = false
        bench.service.beginQuit(handover: false) { completed = true }
        XCTAssertTrue(completed)
        XCTAssertEqual(bench.host.terminated, 1, "ended before beginQuit returned")

        // With a restart under way it comes later, from a timer or an event.
        let other = try Bench()
        other.boot()
        other.manage(chrome)
        other.platform.coldStart(chrome)
        other.send(.relaunch(app: chrome))
        completed = false
        other.service.beginQuit(handover: false) { completed = true }
        XCTAssertFalse(completed)
        XCTAssertEqual(other.host.terminated, 0)
        other.platform.advance(10)
        XCTAssertTrue(completed)
        XCTAssertEqual(other.host.terminated, 1)
    }

    func testALogoutWhileAQuitIsWaitingEndsTheToolOnceAndAnswersEverybody() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        bench.platform.holdLaunches = true
        let open = bench.send(.open(app: chrome, urls: [], restart: false))
        let quit = bench.send(.quit(handover: true))
        XCTAssertNil(bench.answer(quit))

        bench.service.quitForLogout()
        XCTAssertEqual(bench.answer(open)?.exitCode, CLIExit.error)
        XCTAssertEqual(bench.answer(quit)?.exitCode, CLIExit.ok)
        XCTAssertEqual(bench.host.terminated, 1)
        XCTAssertFalse(bench.service.hasWaiters)

        // Whatever still arrives changes nothing: a late completion, a timer, another command.
        let saved = bench.savedState()
        bench.platform.completeHeldLaunches()
        bench.platform.advance(120)
        bench.service.tick()
        XCTAssertEqual(bench.ask(.setEnabled(false)).exitCode, CLIExit.error)
        XCTAssertEqual(bench.savedState(), saved)
        XCTAssertEqual(bench.host.terminated, 1)
    }

    func testAHandoverWaitsForTheReopenAndTheNextVersionLeavesTheAppAlone() throws {
        let bench = try Bench()
        bench.boot()
        bench.manage(chrome)
        let old = bench.platform.coldStart(chrome)
        let restart = bench.send(.relaunch(app: chrome))
        let quit = bench.send(.quit(handover: true))
        XCTAssertNil(bench.answer(quit))
        bench.platform.advance(10)
        XCTAssertEqual(bench.answer(restart)?.exitCode, 0)
        XCTAssertEqual(bench.answer(quit)?.exitCode, 0)
        XCTAssertEqual(bench.host.terminated, 1)
        let reopened = bench.platform.instances(chrome).map(\.key)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(bench.savedState()?.ledger.map(\.key), reopened, "what the old version started is on record for the new one")
        XCTAssertEqual(bench.savedState()?.intents ?? [:], [:])

        bench.kill()
        bench.boot()
        bench.platform.advance(60)
        XCTAssertEqual(bench.platform.terminated, [old], "the new version restarts nothing")
        XCTAssertEqual(bench.platform.instances(chrome).map(\.key), reopened)
        XCTAssertTrue(bench.ask(.status(json: false)).output.contains("Chrome    active"))
    }

    // MARK: The service: undoing without the app

    func testRestoreWithoutTheAppPutsBackOnlyWhatIsStillTheTools() throws {
        // Still ours: put back. Already back: forgotten. Changed by somebody: left and reported.
        let cases: [(found: PlistValue?, exit: Int32, after: PlistValue?, kept: Int)] = [
            (.bool(true), CLIExit.ok, nil, 0),
            (nil, CLIExit.ok, nil, 0),
            (.string("somebody's"), CLIExit.conflicts, .string("somebody's"), 1),
        ]
        for item in cases {
            let desk = try Desk()
            try desk.clientStore.prepare()
            var manifest = Manifest()
            manifest.record([ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
            try desk.clientStore.saveManifest(manifest)
            desk.host.external[.loginItem] = item.found

            let outcome = desk.run(["restore"])
            XCTAssertEqual(outcome.result.exitCode, item.exit, "\(String(describing: item.found))")
            XCTAssertEqual(desk.host.external[.loginItem], item.after)
            XCTAssertEqual(desk.startCalls, 0)
            guard case .value(let left) = desk.clientStore.loadManifest(now: desk.clock) else { return XCTFail("no journal") }
            XCTAssertEqual(left.entries.count, item.kept)
            XCTAssertFalse(desk.clientStore.isLocked())
        }
    }

    func testRestoreWithoutTheAppDoesNotActOnAForgedEntryAndKeepsWhatFailed() throws {
        let desk = try Desk()
        try desk.clientStore.prepare()
        let forged = OwnedTarget.preference(domain: "com.apple.loginwindow", key: "LoginHook", subkey: nil)
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: forged, prior: .string("/tmp/run-me"), ours: .string("x"), writtenAt: 1),
                         ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
        try desk.clientStore.saveManifest(manifest)
        desk.host.external[forged] = .string("x")
        desk.host.external[.loginItem] = .bool(true)
        desk.host.failingTargets = [.loginItem]

        let outcome = desk.run(["restore"])
        XCTAssertEqual(outcome.result.exitCode, CLIExit.conflicts)
        XCTAssertEqual(desk.host.applied, [])
        XCTAssertEqual(desk.host.external[forged], .string("x"))
        guard case .value(let left) = desk.clientStore.loadManifest(now: desk.clock) else { return XCTFail("no journal") }
        XCTAssertEqual(Set(left.entries.map(\.target)), [forged, .loginItem], "what could not be undone stays on record")
    }

    // MARK: Many processes on one state directory

    func testACommandThatMeetsAnAppStillComingUpIsAnsweredWithoutASecondStart() {
        let town = Town(seed: 3)
        town.bootDelay = { 0.4 }
        town.appStarts(.plain, at: 0)
        town.commandLine("status", at: 0.1, ["status"])
        town.run(until: 60)
        XCTAssertEqual(town.broken, [])
        XCTAssertEqual(town.told("status")?.met, .appStarting)
        XCTAssertEqual(town.told("status")?.exitCode, 0, town.account)
        XCTAssertEqual(town.arrivals.count, 1, "nobody started a second instance" + town.account)
    }

    func testACommandThatMeetsARestoreWithoutTheAppIsAnsweredOnceThatIsOver() throws {
        let desk = try Desk()
        try desk.clientStore.prepare()
        // Another command line is restoring while the app is not running (the uninstaller):
        // the lock is held, and not by an app.
        let restoring = Store(home: desk.root)
        XCTAssertTrue(restoring.acquireLock(role: .restore))
        desk.after(0.5) { restoring.releaseLock() }

        let outcome = desk.run(["status"])
        XCTAssertEqual(outcome.result.exitCode, CLIExit.ok, outcome.result.output)
        XCTAssertEqual(desk.startCalls, 1, "started once the lock was seen to be free")
        XCTAssertLessThan(outcome.seconds, 5)
        XCTAssertEqual(desk.arrivals, [.run])
    }

    func testARestoreThatMeetsAnAppOnItsWayOutIsStillCarriedOut() throws {
        let desk = try Desk()
        XCTAssertEqual(desk.appArrives(.plain), .run)
        XCTAssertEqual(desk.run(["autostart", "on"]).result.exitCode, 0)
        XCTAssertEqual(desk.host.external[.loginItem], .bool(true))
        // The app has answered a "quit" and is ending; it holds the lock until its process is gone.
        desk.appStopsServing()
        desk.after(0.2) { desk.appIsGone() }

        let outcome = desk.run(["restore", "--wait"])
        XCTAssertEqual(outcome.result.exitCode, CLIExit.ok, outcome.result.output)
        // (By an app started for it, as the code stands; doing it without the app would be as good.)
        XCTAssertNil(desk.host.external[.loginItem], "undone from the journal the first app left on disk")
        XCTAssertLessThan(outcome.seconds, 5)
    }

    func testAnInstanceWhoseCommandGaveUpWhileItCameUpStaysAsTheAppUntilItIsAskedToQuit() {
        let town = Town(seed: 6)
        // The instance has the lock and has seen the request; before it looks at the inbox for
        // good, the command line's 30 s are over and the request is taken back.
        town.launchDelay = { 29.98 }
        town.bootDelay = { 0.2 }
        town.commandLine("status", at: 0, ["status"])
        town.commandLine("quit", at: 40, ["quit", "--handover"])
        town.run(until: 35)
        XCTAssertEqual(town.told("status")?.exitCode, CLIExit.timeout)
        XCTAssertEqual(town.arrivals.map(\.outcome), [.run])
        XCTAssertEqual(town.running?.foundAtStart, 0, "it found nothing to answer after all" + town.account)
        XCTAssertNotNil(town.running, "and stays: it is the app now, known to the lock and to the next command")

        // What the installer does after a "status" that failed: ask it to quit, and wait.
        town.run(until: 60)
        XCTAssertEqual(town.told("quit")?.output, "quitting")
        XCTAssertNil(town.holder, town.account)
        XCTAssertEqual(town.broken, [])
    }

    func testACommandSentJustBeforeARestoreWithoutTheAppIsAnsweredAfterIt() throws {
        let town = Town(seed: 4)
        town.launchDelay = { 0.3 }
        town.restoreDuration = { 2.0 }
        let store = Store(home: town.root)
        try store.prepare()
        try store.saveConfig(Config(manualZone: "Asia/Tokyo"))
        // The lock is free when "status" looks; before the app it starts is up, the uninstaller
        // begins its restore. The instance waits for it (up to 30 s) and then serves.
        town.commandLine("status", at: 0, ["status"])
        town.commandLine("restore", at: 0.1, ["restore"])
        town.run(until: 60)
        XCTAssertEqual(town.broken, [])
        XCTAssertEqual(town.told("restore")?.exitCode, 0, town.account)
        XCTAssertEqual(town.told("status")?.exitCode, 0, town.account)
        XCTAssertTrue(town.told("status")?.output.hasPrefix("Off") ?? false, "it answers with what the restore left" + town.account)
        XCTAssertEqual(town.arrivals.map(\.outcome), [.run])
    }

    func testAnyNumberOfCommandsAndStartsAtOnceEndAsOneAppThatAnsweredEverybody() {
        // No "quit" and no "restore" in these stories: with them, see the findings C1 and S5.
        let commands: [[String]] = [["status"], ["status", "--json"], ["zone", "Asia/Tokyo"], ["zone", "Europe/Berlin"],
                                    ["enable"], ["disable"], ["autostart", "on"], ["autostart", "off"]]
        for seed in 1...150 {
            let town = Town(seed: UInt64(seed))
            var dice = ReviewDice(seed: UInt64(seed) &* 31)
            town.launchDelay = { [unowned town] in town.dice.chance(0.2) ? town.dice.real(2, 9) : town.dice.real(0.05, 1.5) }
            town.bootDelay = { [unowned town] in town.dice.real(0, 0.5) }
            let commandLines = dice.int(1, 6)
            for index in 0..<commandLines {
                // Some at the very same instant, some spread over a few seconds.
                town.commandLine("c\(index)", at: dice.chance(0.4) ? 0 : dice.real(0, 4), dice.pick(commands))
            }
            for _ in 0..<dice.int(0, 2) { town.appStarts(.plain, at: dice.chance(0.3) ? 0 : dice.real(0, 4)) }
            town.run(until: 60)

            XCTAssertEqual(town.broken, [], "seed \(seed)" + town.account)
            XCTAssertTrue(town.everybodyIsDone, "seed \(seed)" + town.account)
            XCTAssertEqual(town.told.count, commandLines, "seed \(seed)" + town.account)
            XCTAssertEqual(town.told.filter { $0.exitCode != 0 }.map(\.name), [], "seed \(seed)" + town.account)
            XCTAssertEqual(town.arrivals.filter { $0.outcome == .run }.count, 1, "seed \(seed)" + town.account)
            XCTAssertNotNil(town.running, "seed \(seed)" + town.account)
            for arrival in town.arrivals where arrival.outcome != .run {
                XCTAssertEqual(arrival.outcome, .appAlreadyRuns(pid: town.running?.pid ?? 0), "seed \(seed)" + town.account)
            }
        }
    }

    func testAnInstanceThatComesUpLateNeverOutlivesAQuit() {
        // The defect that the first run of the installer showed (plan U2.3 B), with the real
        // command line, store and service: two instances are started for two commands, the
        // first answers both and is then asked to quit; the other comes up before, during or
        // long after that. Nobody may be left holding the state directory.
        for seed in 1...150 {
            let town = Town(seed: UInt64(seed))
            var dice = ReviewDice(seed: UInt64(seed) &* 131)
            let first = dice.real(0.1, 1.5)
            let second = dice.chance(0.5) ? dice.real(0.1, 8) : dice.real(8, 40)
            var delays = [first, second]
            town.launchDelay = { delays.isEmpty ? 0.3 : delays.removeFirst() }
            town.bootDelay = { [unowned town] in town.dice.real(0, 0.3) }
            town.exitDelay = { [unowned town] in town.dice.real(0, 1.0) }
            town.commandLine("status", at: 0, ["status"])
            town.commandLine("zone", at: dice.real(0, 0.05), ["zone", "Asia/Tokyo"])
            town.commandLine("quit", at: dice.real(2.5, 7), [dice.chance(0.5) ? "quit" : "quit --handover"].flatMap { $0.split(separator: " ").map(String.init) })
            town.run(until: 120)

            XCTAssertEqual(town.broken, [], "seed \(seed)" + town.account)
            XCTAssertTrue(town.everybodyIsDone, "seed \(seed)" + town.account)
            XCTAssertEqual(town.told.filter { $0.exitCode != 0 }.map(\.name), [], "seed \(seed)" + town.account)
            XCTAssertEqual(town.told("quit")?.output, "quitting", "seed \(seed)" + town.account)
            XCTAssertEqual(town.arrivals.count, 2, "seed \(seed)" + town.account)
            XCTAssertEqual(town.arrivals.filter { $0.outcome == .run }.count, 1, "seed \(seed)" + town.account)
            XCTAssertNil(town.holder, "seed \(seed): somebody still holds the state directory" + town.account)
            XCTAssertFalse(Store(home: town.root).isLocked(), "seed \(seed)" + town.account)
        }
    }
}

// MARK: - Review of f4361fa..HEAD (service, store, command line): stories with several processes
//
// Added by the review before the first prerelease; in this file because the harnesses above
// (Town, Desk) are private to it. Each test named test<id>_… failed on the code as reviewed.

final class ServiceReviewStoriesTests: XCTestCase {

    // MARK: R2 — the instance that lost its state directory takes the login item away from the instance that came next

    func testR2_theLoginItemOfTheNextInstanceSurvivesTheLeavingOfTheOneThatLostItsDirectory() {
        let town = Town(seed: 21)
        // Once the inbox directory is deleted the watcher of the first app sees nothing more
        // (InboxWatcher.swift); what is left is its look every five seconds.
        town.pollInterval = 5
        town.appStarts(.plain, at: 0)
        town.commandLine("on", at: 0.5, ["autostart", "on"])
        // "Reset and set up again": the folder is deleted while the app runs, and the next
        // command follows at once.
        town.happens(at: 7, "the state directory is deleted") { [root = town.root] in
            try? FileManager.default.removeItem(at: root)
        }
        town.commandLine("on again", at: 7.5, ["autostart", "on"])
        town.run(until: 60)

        // (For a few seconds two instances are alive, the old one on its way out: that is the
        // design, and the only remark the town makes here.)
        XCTAssertEqual(town.broken.filter { !$0.hasPrefix("two instances hold the state directory") }, [], town.account)
        XCTAssertEqual(town.told("on")?.exitCode, 0, town.account)
        XCTAssertEqual(town.told("on again")?.output, "start at login: on", town.account)
        XCTAssertEqual(town.instances.filter { !$0.gone }.count, 1, "one app is left, the new one" + town.account)
        // The new instance found the item registered and answered "on" without a journal entry
        // of its own; seconds later the old one, leaving, took "its" item back.
        XCTAssertEqual(town.external[.loginItem], .bool(true),
                       "the user was told \"start at login: on\" by the app that is running, and the login item is gone" + town.account)
    }

    /// The control: when the old instance has left before the next command, all is well.
    func testR2_afterTheOldInstanceHasLeftAutostartOnRegistersAgain() {
        let town = Town(seed: 22)
        town.pollInterval = 5
        town.appStarts(.plain, at: 0)
        town.commandLine("on", at: 0.5, ["autostart", "on"])
        town.happens(at: 7, "the state directory is deleted") { [root = town.root] in
            try? FileManager.default.removeItem(at: root)
        }
        town.commandLine("on again", at: 20, ["autostart", "on"])
        town.run(until: 60)
        XCTAssertEqual(town.broken, [], town.account)
        XCTAssertEqual(town.told("on again")?.output, "start at login: on", town.account)
        XCTAssertEqual(town.external[.loginItem], .bool(true), town.account)
    }

    // MARK: A1 — S13 again: the size of a request is checked with a time stamp of one character

    func testA1_addressesThatFitOnlyWithoutTheRealTimeStampAreAUsageError() throws {
        let desk = try Desk()
        XCTAssertEqual(desk.appArrives(.plain), .run)
        XCTAssertEqual(desk.run(["zone", "Asia/Tokyo"]).result.exitCode, 0)
        XCTAssertEqual(desk.run(["rule", "set", "chrome"]).result.exitCode, 0)

        // Two addresses that make the request exactly as large as a request may be when it is
        // encoded the way CLIArguments checks it: with the id of zeros and the time stamp "0".
        func addresses(padding: Int) -> [String] {
            ["https://example.com/1?q=" + String(repeating: "a", count: 1900),
             "https://example.com/2?q=" + String(repeating: "a", count: padding)]
        }
        func checkedSize(_ urls: [String]) throws -> Int {
            try JSONSerialization.data(withJSONObject: [
                "id": "00000000-0000-0000-0000-000000000000", "createdAt": 0.0, "command": "open",
                "app": "com.google.Chrome", "urls": urls, "restart": false,
            ] as [String: Any], options: [.sortedKeys]).count
        }
        var padding = 1900
        while try checkedSize(addresses(padding: padding + 1)) <= CLIProtocol.maxRequestBytes { padding += 1 }
        let urls = addresses(padding: padding)
        XCTAssertLessThanOrEqual(urls.map(\.count).max() ?? 0, CLIProtocol.maxURLLength)
        // (On the code as reviewed CLIArguments.parse lets these through.)

        let outcome = desk.run(["open", "chrome"] + urls)
        // The request that is really sent carries the time of day (seventeen characters on a
        // Mac today), is larger than a request may be, and Store.submit fails: "did not answer".
        XCTAssertNotEqual(outcome.result.output, "ZoneCloak isn't responding",
                          "exit \(outcome.result.exitCode): nothing was sent to the app, which is running")
    }
}

// MARK: - What the check of the review of the service added (in this file because Town is private to it)

final class ServiceVerifyStoriesTests: XCTestCase {

    /// "Reset and set up again": the folder is deleted while the app runs and the next command
    /// follows at once. An instance that left the login item to every successor left it to this
    /// one as well, which starts from nothing: its setting says "off", its journal is empty,
    /// and the item the old one registered stayed registered. The item is left only to a
    /// successor whose settings ask for it.
    func testV5_afterAResetNoLoginItemIsLeftThatNeitherSettingNorJournalKnows() {
        let town = Town(seed: 31)
        town.pollInterval = 5
        town.appStarts(.plain, at: 0)
        town.commandLine("on", at: 0.5, ["autostart", "on"])
        town.happens(at: 7, "the state directory is deleted") { [root = town.root] in
            try? FileManager.default.removeItem(at: root)
        }
        // Setting up again. Start at login is not asked for this time.
        town.commandLine("zone", at: 7.5, ["zone", "Asia/Tokyo"])
        town.run(until: 60)

        XCTAssertEqual(town.broken.filter { !$0.hasPrefix("two instances hold the state directory") }, [], town.account)
        XCTAssertEqual(town.told("zone")?.exitCode, 0, town.account)
        let left = town.instances.filter { !$0.gone }
        XCTAssertEqual(left.count, 1, "one app is left, the new one" + town.account)
        guard let service = left.first?.service else { return XCTFail("no app is left" + town.account) }
        XCTAssertFalse(service.driver.config.startAtLogin, "the new app's setting says: not at login")
        XCTAssertNil(service.manifest.entry(for: .loginItem), "and its journal has no entry")
        let line = MenuModel.build(service.menuInput(), language: .en).first { $0.command == .toggleStartAtLogin }
        // Either the item is gone, or the tool says that it is there.
        XCTAssertFalse(town.external[.loginItem] == .bool(true) && line?.title == "start at login: off",
                       "the tool still starts at login: the item the old instance registered is left with nothing that records it, "
                       + "and the menu says \"\(line?.title ?? "")\"" + town.account)
    }
}
