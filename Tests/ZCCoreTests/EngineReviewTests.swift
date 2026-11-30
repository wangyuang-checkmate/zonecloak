import XCTest
@testable import ZCCore

/// Findings of the review of the engine before the first prerelease (f4361fa..8b5b8d7).
/// Every test here fails on 8b5b8d7 because of the finding it is named after.
final class EngineReviewTests: XCTestCase {

    private let chrome = FakePlatform.chrome
    private let word = FakePlatform.word

    // MARK: Helpers (planner level, as in PlannerLifecycleReviewTests)

    private func userLaunch(_ b: BundleID, urls: [String] = []) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: [])
    }

    private func kinds(_ sim: Sim, _ b: BundleID) -> [AppReport.Kind] {
        sim.reports.filter { $0.bundleID == b }.map(\.kind)
    }

    private func phase(_ sim: Sim, _ b: BundleID) -> IntentPhase? { sim.state.intents[b]?.phase }

    /// One planner step whose actions the simulator does NOT carry out: the test plays the platform.
    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequests(_ actions: [Action]) -> [LaunchRequest] {
        actions.compactMap { if case .launch(let r) = $0 { return r } else { return nil } }
    }

    private func terminations(_ actions: [Action]) -> [ProcKey] {
        actions.compactMap { if case .terminate(let k) = $0 { return k } else { return nil } }
    }

    /// Word was running in the wrong zone, the user asked for a restart, Word quit, and the reopen
    /// has been handed to the system. Its completion is outstanding: the launch hangs.
    private func reopenInFlight(unreadable: Bool = true, enforce: Enforce = .ask) -> Sim {
        let sim = Sim()
        if unreadable { sim.envUnreadable = [Sim.word] }
        sim.rule(Sim.word, .follow, enforce: enforce)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        return sim
    }

    // MARK: Helpers (service level, as in ServiceHardeningTests)

    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-review-engine-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        replies = [:]
    }

    override func tearDownWithError() throws {
        store.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    private func boot() {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        made.start()
    }

    @discardableResult
    private func send(_ command: CLICommand) -> String {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        return id
    }

    private func manage(_ app: BundleID, enforce: String = "ask") {
        XCTAssertEqual(replies[send(.setZone("Asia/Tokyo"))]?.first?.exitCode, 0)
        XCTAssertEqual(replies[send(.setRule(app: app, mode: "follow", enforce: enforce))]?.first?.exitCode, 0)
    }

    /// Makes every atomic write of that file fail: a directory sits where its temporary file goes.
    private func blockWrites(of url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    }

    private func stateOnDisk() -> EngineState? {
        if case .value(let state) = Store(home: root).loadState(now: platform.clock) { return state }
        return nil
    }

    // MARK: - E1. A quit request that is REPEATED while the last save failed drops a promise
    // whose first request went out.
    //
    // Design, section 3: "重开的承诺没写进磁盘，就不发退出请求 ... 这次重启就此作废". That is right for the
    // first request. A repeat (after 3 s, and after half the quit timeout) comes with a step
    // that saves nothing; the driver then asks "did the LAST save work?", which is a question
    // about some other step, and the planner's answer to "not sent" is "nothing was quit and
    // nothing is owed". The app was asked three seconds ago and is on its way out.

    func testE1_aRepeatedQuitRequestHeldBackDoesNotDropAPromiseWhoseFirstRequestWentOut() {
        final class Disk {
            var works = true
            var lastSaveWorked = true
            var holds = EngineState().persisted
        }
        let disk = Disk()
        let platform = FakePlatform()
        var config = Config(manualZone: "Asia/Tokyo")
        config.rules[chrome] = Rule(mode: .follow, enforce: .ask)
        let driver = EngineDriver(platform: platform, config: config, state: EngineState(), save: { state in
            disk.lastSaveWorked = disk.works
            if disk.works { disk.holds = state.persisted }
        })
        driver.stateIsOnDisk = { disk.lastSaveWorked }
        platform.driver = driver
        var reports: [AppReport] = []
        driver.onReport = { reports.append($0) }
        driver.start()

        // A browser that takes six seconds to quit (docs/DESIGN.md section 5: Firefox took longer).
        platform.quitDelay = 6
        let old = platform.coldStart(chrome)
        driver.send(.userRelaunch(bundleID: chrome, urls: []))
        XCTAssertEqual(platform.terminated, [old], "precondition: Chrome has been asked to quit")
        XCTAssertEqual(disk.holds.intents[chrome]?.victims, [old], "precondition: and the promise to reopen it is on disk")

        // The disk stops taking writes. One second later something that has nothing to do with
        // Chrome is to be saved (here a verification result; a ledger entry of another app does the same).
        disk.works = false
        platform.advance(1)
        driver.send(.verification(VerifyKey(bundleID: word, appVersion: "1.0", osBuild: platform.osBuild, injection: .explicitEnv), .pass))
        platform.advance(30)

        XCTAssertFalse(reports.contains(AppReport(chrome, .abandoned(.notSaved))),
                       "\"the app was never asked to quit\" is said of an app that was asked to quit")
        XCTAssertEqual(platform.instances(chrome).count, 1,
                       "Chrome quit because the tool asked it to, and the promise to reopen it is on disk: it has to come back")
    }

    /// The same through the service, to show what the user is told and what the disk holds.
    func testE1_whatTheUserIsToldWhenARepeatIsHeldBack() throws {
        boot()
        manage(chrome)
        manage(word)
        platform.quitDelay = 6
        let old = platform.coldStart(chrome)
        let restart = send(.relaunch(app: chrome))
        XCTAssertEqual(platform.terminated, [old], "precondition: Chrome has been asked to quit")
        XCTAssertEqual(stateOnDisk()?.intents[chrome]?.victims, [old], "precondition: the promise is on disk")

        // The disk fills up; the user opens Word through the tool while Chrome is on its way out.
        try blockWrites(of: store.stateURL)
        platform.advance(1)
        send(.open(app: word, urls: [], restart: false))
        platform.advance(30)

        let answer = replies[restart]?.first
        XCTAssertEqual(platform.instances(chrome).count, 1,
                       "Chrome is closed and stays closed; the restart was answered with exit \(answer?.exitCode ?? -1): \"\(answer?.output ?? "")\"")
    }

    // MARK: - E2. A launch whose completion never comes casts doubt on every later start of the
    // app, for as long as the tool runs.
    //
    // 8b5b8d7 keeps a launch that was given up "until its completion arrives". When it never
    // arrives, every later launch of the app that carries another zone ends "disputed": no
    // ledger entry, reported as landed in another zone, flagged "needs a restart"; the restart
    // the user then asks for ends the same way. With an environment that cannot be read there
    // is no way out but quitting the tool.

    func testE2_aLaunchThatNeverCompletesCastsItsDoubtOnce() {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        // A start with Asia/Tokyo that the system never answers.
        sim.holdLaunches = true
        sim.send(userLaunch(Sim.word))
        sim.advance(sim.config.timing.intentExpiry + 30)
        XCTAssertTrue(sim.state.lateLaunches.isEmpty, "precondition: the launch has been given up")
        sim.holdLaunches = false

        // The zone is changed. An hour later the user starts Word through the tool; from then
        // on, whenever the menu says Word needs a restart, the user restarts it through the tool.
        sim.config.manualZone = "America/Los_Angeles"
        sim.send(.configChanged)
        sim.advance(3600)
        sim.clearActions()
        sim.send(userLaunch(Sim.word))
        sim.advance(10)
        var restarts = 0
        for _ in 0..<3 {
            sim.advance(3600)
            if sim.row(Sim.word).status == .needsRelaunch {
                restarts += 1
                sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
                sim.advance(30)
            }
        }

        // Every one of these processes was started by the tool with TZ=America/Los_Angeles
        // (Sim.deliver passes the request's environment on), four hours after the lost launch.
        XCTAssertEqual(sim.launches.map { $0.environment["TZ"] }, Array(repeating: "America/Los_Angeles", count: sim.launches.count))
        XCTAssertEqual(sim.instances(Sim.word).count, 1)
        // The lost launch can have made one process at most, so it casts its doubt once: the
        // first start after it is not claimed (it might be the lost launch going through at
        // last), and everything after that is.
        XCTAssertEqual(restarts, 1, "the user restarted Word \(restarts) times")
        XCTAssertEqual(kinds(sim, Sim.word).filter { $0 == .misdelivered }.count, 1, "reports: \(kinds(sim, Sim.word))")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // MARK: - E3. The product of a reopen that an earlier run handed to the system is recognised
    // only by a REPEATED reopen. While the question "reopen it?" is pending there is no repeat,
    // and the product, when the system goes through with the launch, is taken for a cold start:
    // flagged, and with a rule that repairs automatically, quit and started once more.
    //
    // Design, section 3: "工具死后补做的重开，承认“上一次交出时刻起”启动的进程为产物 ... 否则工具会把自己刚重开的
    // 应用当成冷启动再退出一次". `handedOver` is set on this path too; nothing reads it.

    func testE3_theProductOfAHandedOverReopenThatShowsUpWhileTheQuestionIsPendingIsNotQuitAgain() {
        let sim = reopenInFlight(unreadable: true, enforce: .auto)
        guard case .launching(let since, let passed)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        XCTAssertEqual(passed, "Asia/Tokyo")
        // The launch hangs behind a system dialog. The tool dies and is back two minutes later.
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser, "precondition: too old to be repeated silently, so the user is asked")
        XCTAssertEqual(sim.state.handedOver[Sim.word]?.since, since, "precondition: the hand-over is remembered")

        // Half a minute later somebody answers the dialog: the system goes through with the
        // launch it was handed, and Word starts with the zone that launch carried.
        sim.world.now += 30
        let product = sim.coldStart(Sim.word, tz: "Asia/Tokyo")
        sim.advance(1)

        XCTAssertEqual(sim.terminated, [], "the tool quits the app it has itself reopened")
        // Nothing is claimed about it either: in the same moment the user may have started the
        // app (that is what a pending question usually ends with), and with an environment that
        // cannot be read the two look alike. It is flagged, and the user decides.
        XCTAssertNil(sim.state.ledger[product])
        XCTAssertEqual(sim.status(product), .needsRelaunch)
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [], "also not a while later")
    }

    /// The same root on a sequence that was measured (docs/DESIGN.md section 5: on macOS 26.7.2
    /// LaunchServices once answered "failed" for a launch, and the app then appeared all the
    /// same). The reopen is reported as failed and the user is asked; a second later the app is
    /// there, started with what the reopen passed, and is taken for a cold start.
    func testE3_theProductOfAReopenThatWasAnsweredWithFailedIsNotQuitAgain() throws {
        let sim = reopenInFlight(unreadable: true, enforce: .auto)
        let reopen = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        XCTAssertEqual(reopen.tz, "Asia/Tokyo")
        sim.clearActions()
        sim.send(.launchCompleted(bundleID: Sim.word, opID: reopen.opID, outcome: LaunchOutcome(key: nil, error: "failed")))
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser, "precondition: the user is asked")

        sim.world.now += 1
        let product = sim.coldStart(Sim.word, tz: "Asia/Tokyo")
        sim.advance(1)

        XCTAssertEqual(sim.terminated, [], "the tool quits the app it has itself reopened")
        // Nothing is claimed about it either: in the same moment the user may have started the
        // app (that is what a pending question usually ends with), and with an environment that
        // cannot be read the two look alike. It is flagged, and the user decides.
        XCTAssertNil(sim.state.ledger[product])
        XCTAssertEqual(sim.status(product), .needsRelaunch)
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [], "also not a while later")
    }

    // MARK: - E4. `handedOver` keeps the time of the earlier hand-over and not its zone. A
    // repeated reopen that carries another zone claims the earlier launch's product with ITS zone.
    //
    // Design, section 3 (the rule of L7): "两次带着不同时区的启动落在同一个进程上时 ... 哪一次造出了它无从得知：
    // 这个进程不记入台账、不声称“已生效”".

    func testE4_aRepeatedReopenWithAnotherZoneDoesNotClaimTheProductOfTheFirstHandOver() throws {
        let sim = reopenInFlight(unreadable: true)
        guard case .launching(_, let passed)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        XCTAssertEqual(passed, "Asia/Tokyo")
        // The launch hangs. The tool dies and is back two minutes later: the user is asked.
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        // The user changes the zone, and then answers "reopen it".
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        XCTAssertEqual(repeated.environment["TZ"], "America/Los_Angeles")

        // The system goes through with the launch it had first (Asia/Tokyo) and hands the
        // second open to that instance: the repeated reopen completes with it.
        sim.world.now += 0.5
        let only = ProcKey(pid: 7400, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: only)))
        _ = step(sim, .procsChanged)

        XCTAssertNotEqual(sim.state.ledger[only]?.tz, "America/Los_Angeles",
                          "the process was started by the first hand-over, with Asia/Tokyo")
        XCTAssertNotEqual(sim.status(only), .active(.injected), "\"in effect\" for a process that runs in another zone")
    }

    /// The other side of the same rule, found by the random driver once the rule above was in
    /// (seed 7102871 with the short time constants): the doubt is about a process that does not
    /// show what it was started with. One that shows the zone of the repeat is the repeat's
    /// work, and is claimed as that.
    func testE4_aRepeatedReopenClaimsItsProductWhereTheProcessShowsTheZoneItPassed() throws {
        let (sim, repeated) = try repeatedReopenWithAnotherZone()
        sim.world.now += 0.5
        let own = ProcKey(pid: 7410, start: sim.world.now)
        sim.world.procs.append(Proc(key: own, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .readable(tz: "America/Los_Angeles", hasTZFILE: false)))
        sim.world.now += 0.3
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: own)))
        _ = step(sim, .procsChanged)

        XCTAssertEqual(reported(produced, Sim.word), [.launched], "the repeat's own product, by what the process shows")
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        XCTAssertFalse(sim.state.contested.contains(own))
        XCTAssertNil(sim.state.intents[Sim.word], "the app is back: the promise is kept")
    }

    /// And one that shows the zone of the first hand-over is that hand-over's work: it is the
    /// tool's, with the zone it was really given, which is no longer the one that is wanted.
    func testE4_aRepeatedReopenTakesAProcessThatShowsTheFirstZoneForTheFirstHandOversWork() throws {
        let (sim, repeated) = try repeatedReopenWithAnotherZone()
        sim.world.now += 0.5
        let first = ProcKey(pid: 7420, start: sim.world.now)
        sim.world.procs.append(Proc(key: first, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .readable(tz: "Asia/Tokyo", hasTZFILE: false)))
        sim.world.now += 0.3
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: first)))
        _ = step(sim, .procsChanged)

        XCTAssertEqual(reported(produced, Sim.word), [.launched])
        XCTAssertEqual(sim.state.ledger[first]?.tz, "Asia/Tokyo", "what the process was started with")
        XCTAssertFalse(sim.state.contested.contains(first))
        XCTAssertEqual(sim.status(first), .needsRelaunch, "it runs in the zone that was wanted then, not the one wanted now")
    }

    /// A process that shows neither zone was started by neither launch: nothing is claimed.
    func testE4_aRepeatedReopenClaimsNothingAboutAProcessThatShowsNeitherZone() throws {
        let (sim, repeated) = try repeatedReopenWithAnotherZone()
        sim.world.now += 0.5
        let other = ProcKey(pid: 7430, start: sim.world.now)
        sim.world.procs.append(Proc(key: other, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .readable(tz: nil, hasTZFILE: false)))
        sim.world.now += 0.3
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: other)))
        _ = step(sim, .procsChanged)

        XCTAssertFalse(reported(produced, Sim.word).contains(.launched))
        XCTAssertNil(sim.state.ledger[other])
        XCTAssertNotEqual(sim.status(other), .active(.injected))
    }

    /// Word's reopen was handed over with Asia/Tokyo and hangs; the tool dies and comes back two
    /// minutes later; the user changes the zone and then answers "reopen it".
    private func repeatedReopenWithAnotherZone() throws -> (Sim, LaunchRequest) {
        let sim = reopenInFlight(unreadable: false)
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser, "precondition: the user is asked")
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        XCTAssertEqual(repeated.environment["TZ"], "America/Los_Angeles")
        return (sim, repeated)
    }

    private func reported(_ actions: [Action], _ b: BundleID) -> [AppReport.Kind] {
        actions.compactMap { action -> AppReport.Kind? in
            if case .report(let report) = action, report.bundleID == b { return report.kind } else { return nil }
        }
    }

    /// What the random driver found on a fresh seed (7102226 with the short time constants, on
    /// the code as it is): the repeat takes whatever started since the first hand-over and is
    /// not listed yet for its product. Here that is an instance somebody else drives, started
    /// 0.7 s before the user answered the question. Adoption at the start of the tool asks
    /// for an ordinary start; the repeat asks for nothing.
    func testE4_aRepeatedReopenDoesNotTakeAnInstanceOfSomebodyElseForItsProduct() throws {
        let sim = reopenInFlight(unreadable: true)
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser, "precondition: the user is asked")

        // Forty seconds later a test driver starts a Word of its own. The process list does not
        // show it yet when the user answers "reopen it".
        sim.world.now += 40
        let driven = ProcKey(pid: 7500, start: sim.world.now)
        sim.world.now += 0.7
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        XCTAssertFalse(repeated.newInstance, "precondition: nothing is listed, so no new instance is asked for")
        // The open lands on the driver's instance, which is listed by now.
        sim.world.now += 0.5
        sim.world.procs.append(Proc(key: driven, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: false,
                                    extraArgs: ["--user-data-dir=/tmp/driver"], env: .unreadable))
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: driven)))
        _ = step(sim, .procsChanged)

        let said = produced.compactMap { action -> AppReport.Kind? in
            if case .report(let report) = action, report.bundleID == Sim.word { return report.kind } else { return nil }
        }
        XCTAssertFalse(said.contains(.launched), "reported as a new instance started by the tool; the app the tool quit is not back")
        XCTAssertNil(sim.state.ledger[driven], "somebody else's child process, with its own arguments, is not a launch of the tool")
        XCTAssertNotEqual(sim.status(driven), .active(.injected), "\"in effect\" for a process that was started without a zone")

        // What follows from the entry: the instance counts as the tool's own, and is quit with the rest.
        sim.coldStart(Sim.word)
        sim.config.manualZone = "America/Los_Angeles"
        sim.send(.configChanged)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertFalse(sim.terminated.contains(driven), "an instance somebody else drives, next to another, is never quit")
    }

    // MARK: - E5. An app WITHOUT a rule that the tool starts while the login session holds a
    // variable that is not the configured carrier (the self-check's seconds) gets that variable's
    // zone written into its own environment.
    //
    // `passesZone` says of that variable: "there for a moment only". For an app without a rule
    // the wanted zone IS that variable (`want` falls back to `carrierZone`), so the moment's
    // zone is what the tool now pins to the app for as long as it runs.

    func testE5_anAppWithoutARuleIsNotPinnedToAZoneThatIsInTheSessionForAMoment() {
        boot()
        manage(chrome)
        // Word has no rule. It still carries the zone it was given while it had one: the menu
        // shows it as "stale" and offers the restart that brings it back to the real zone.
        let stale = platform.coldStart(word, tz: "Asia/Tokyo")
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == word }?.status, .stale)

        // The self-check has its zone in the session for a few seconds; the user clicks "restart".
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        service.perform(.relaunch(word))
        platform.advance(5)
        service.endSessionProbe()
        platform.advance(10)

        XCTAssertFalse(platform.instances(word).contains { $0.key == stale }, "precondition: Word was restarted")
        XCTAssertEqual(platform.launches.last?.bundleID, word)
        XCTAssertEqual(platform.launches.last?.environment ?? [:], [:],
                       "an app without a rule is started without a zone of its own, least of all the self-check's")
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == word }?.status ?? .unmanaged, .unmanaged,
                       "the restart that was to bring Word back to the real zone left it in the self-check's")
    }

    /// How a user gets there without meaning to (this part is older than this round: `want`
    /// takes whatever the session holds for the carrier). For the seconds of the self-check
    /// every running app without a rule counts as "stale" and the menu offers to restart it;
    /// the restart then quits an app that was running in the real zone and brings it back in
    /// the self-check's.
    func testE5_duringTheSelfCheckAnAppInTheRealZoneIsNotOfferedARestartThatPinsTheCheckZone() {
        boot()
        manage(chrome)
        let fine = platform.coldStart(word)     // no rule, no zone of its own: nothing to do with the tool
        XCTAssertNil(service.driver.rows().first { $0.bundleID == word }, "precondition: not even listed")

        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        service.driver.refresh()
        let offered = MenuModel.build(service.menuInput(), language: .en).contains { $0.trailingCommand == .relaunch(word) }
        XCTAssertFalse(offered, "the menu offers to restart Word, which runs in the real zone")
        service.perform(.relaunch(word))
        platform.advance(5)
        service.endSessionProbe()
        platform.advance(10)

        XCTAssertTrue(platform.instances(word).contains { $0.key == fine }, "Word was quit")
        XCTAssertFalse(platform.launches.contains { $0.bundleID == word && $0.environment["TZ"] == "Europe/Berlin" },
                       "and started again with the self-check's zone in its environment")
    }

    // MARK: - E7 (a suspicion; the premise is not verified on a Mac). "Foreign" is also what an
    // ordinary start looks like for as long as its arguments cannot be read (MacPlatform:
    // "a process that is still starting has no arguments yet"; ProcProbe then reports no
    // arguments and an unreadable environment). A reopen "asks for a new instance whenever only
    // instances of somebody else are left": such an instance of the user's own is "somebody
    // else's" for that moment, and the tool starts a second instance next to it.

    func testE7_aReopenDoesNotStartASecondInstanceNextToOneThatCannotBeJudgedYet() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(1)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty, "precondition: Word has quit; the reopen is due in 2.5 s")
        // The user starts Word from the Dock. When the reopen is due, the process is listed,
        // a child of launchd, and its arguments cannot be read yet.
        sim.world.now += 2.4
        let docked = ProcKey(pid: 7600, start: sim.world.now)
        sim.world.procs.append(Proc(key: docked, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: nil, env: .unreadable))
        sim.advance(1)

        XCTAssertFalse(sim.launches.contains { $0.newInstance }, "a new instance is asked for next to the one the user has just started")
        XCTAssertEqual(sim.instances(Sim.word).count, 1, "two instances of Word are running")
    }

    // MARK: - E6. `handedOver` outlives its promise when the promise is replaced within one step.
    //
    // "A hand-over by an earlier run matters as long as its promise does": the entry is dropped
    // when the app has no promise at the end of a step. A request that takes the place of an
    // overdue reopen ends the old promise and begins a new one in the same step, so the entry
    // stays, and the reopen of the NEW promise is told that it repeats the old hand-over.

    func testE6_aHandOverIsForgottenWithItsPromise() throws {
        let sim = reopenInFlight(unreadable: true)
        guard case .launching(let since, _)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        // The tool dies and is back at once: the reopen is repeated, and hangs like the first.
        sim.world.now += 5
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(sim.state.pendingLaunches[Sim.word]?.handOver?.since, since, "precondition: the repeat knows of the hand-over")
        sim.advance(sim.config.timing.launchTimeout + 5)
        // The user gives up waiting, starts Word from the Dock, and restarts it through the tool.
        sim.coldStart(Sim.word)
        sim.advance(30)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertEqual(sim.state.intents[Sim.word]?.source, .manual, "precondition: a new promise has taken the place of the old one")
        XCTAssertNil(sim.state.handedOver[Sim.word], "the promise that hand-over belonged to is gone")
        sim.advance(5)
        let reopen = try XCTUnwrap(sim.state.pendingLaunches[Sim.word], "precondition: the new promise's reopen is in flight")
        XCTAssertNil(reopen.handOver, "this reopen repeats nothing: only a process that starts after it can be its product")
    }
}
