import XCTest
@testable import ZCCore

/// Probes written while checking the findings of the zone review (ids as in
/// `PlannerZonesReviewTests`).
///
/// `testBUG_...` tests failed when they were written: each one is a further way to reach a
/// finding that was confirmed, or a defect found on the way, and each now pins the fix.
/// `testNOTE_...` tests pin an observation a verdict rested on (a behaviour a fix must keep).
/// Two notes described traps in a suggested fix; the fix avoids them, and those two are now
/// `testZ5_...` regression tests, as is the one for Z15.
final class ZonesVerifyProbeTests: XCTestCase {

    private let foreignArgs = ["--user-data-dir=/tmp/other-profile"]
    private let viewer = "com.example.Viewer"

    private func userLaunch(_ b: BundleID, urls: [String] = []) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: [])
    }

    /// One planner step whose actions the simulator does not carry out.
    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequests(in actions: [Action]) -> [LaunchRequest] {
        actions.compactMap { if case .launch(let request) = $0 { return request } else { return nil } }
    }

    private func terminates(in actions: [Action]) -> [ProcKey] {
        actions.compactMap { if case .terminate(let key) = $0 { return key } else { return nil } }
    }

    @discardableResult
    private func add(_ sim: Sim, _ b: BundleID, pid: Int32, start: Timestamp, env: EnvRead,
                     parentIsLaunchd: Bool? = true, extraArgs: [String]? = []) -> ProcKey {
        let key = ProcKey(pid: pid, start: start)
        sim.world.procs.append(Proc(key: key, bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: parentIsLaunchd,
                                    extraArgs: extraArgs, env: env))
        return key
    }

    private func changeSystemZone(_ sim: Sim, to zone: ZoneID) {
        let from = sim.world.systemZone
        sim.world.systemZone = zone
        sim.send(.carrierChanged(.systemZone(from: from, to: zone)))
    }

    private func enterScopeC(_ sim: Sim, zone: ZoneID = "Asia/Tokyo") {
        sim.config.homeZone = sim.world.systemZone
        changeSystemZone(sim, to: zone)
        sim.config.carrier = .system
        sim.send(.configChanged)
    }

    // MARK: - Z1

    // A fix for Z1 must tell a new login from a tool that came back within the same login: after
    // a crash the session variable is still in the session, and what the log says about the
    // processes of this login is still true. Clearing the log at every tool start would break this.
    func testNOTE_Z1_entriesOfThisLoginStillCountAfterTheToolComesBack() {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.config.carrier = .session
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.world.sessionZone = "Asia/Tokyo"
        sim.send(.carrierChanged(.sessionSet("Asia/Tokyo")))
        sim.advance(20)
        let inherited = sim.coldStart(Sim.chrome)       // born with the variable; its environment cannot be read
        XCTAssertEqual(sim.status(inherited), .active(.presumed))
        sim.advance(600)
        sim.clearActions()
        sim.crashAndRestart()                           // same login: the variable is still there
        sim.advance(30)
        XCTAssertEqual(sim.status(inherited), .active(.presumed))
        XCTAssertTrue(sim.terminated.isEmpty)
    }

    // MARK: - Z3

    // Z3, a third consequence of the same assumption: an address is handed to the instance that
    // nothing pins to the home zone.
    func testBUG_Z3b_nothingIsHandedToAnAppKeptRealThatNothingPins() {
        let sim = Sim()
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.advance(100)
        enterScopeC(sim, zone: "Asia/Tokyo")
        XCTAssertTrue(Planner.hasWrongZoneInstance(Sim.word, sim.state, sim.config, sim.world),
                      "whether it still shows the home zone is not known")
        sim.clearActions()
        sim.send(userLaunch(Sim.word, urls: ["https://example.com/"]))
        XCTAssertFalse(sim.reports.contains(AppReport(Sim.word, .delivered)))
    }

    // MARK: - Z4

    // Z4, the restart side of it: after the launch timeout the user starts the app from the Dock.
    // The row says "needs restart" and offers the button; the engine answers "busy" for the rest
    // of the ten minutes.
    func testBUG_Z4b_afterAnOverdueReopenARestartOfTheAppTheUserStartedIsNotRefused() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.holdLaunches = true                         // the reopen is stuck and never completes
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        sim.advance(sim.config.timing.launchTimeout + 5)
        let own = sim.coldStart(Sim.word)               // the user starts it from the Dock
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertFalse(sim.reports.contains(AppReport(Sim.word, .launchIgnored(.busy))),
                       "the row offers 'Restart', and the engine refuses it as busy")
        XCTAssertEqual(sim.terminated, [own])
    }

    // MARK: - Z5

    /// Scope C after a login: the user changed the system zone from Tokyo to New York while the
    /// tool was not running, then logged out and in. The system restored one app before the tool
    /// started; it was born under the new zone and is exactly as its rule wants it.
    private func restoredAfterAChangeTheToolDidNotSee() -> (sim: Sim, restored: ProcKey) {
        let sim = Sim(systemZone: "America/New_York")
        sim.config.carrier = .system
        sim.config.homeZone = "Asia/Shanghai"
        sim.rule(Sim.word, .follow, enforce: .auto)
        let t = sim.world.now
        sim.world.loginTime = t - 60
        let restored = add(sim, Sim.word, pid: 701, start: t - 40, env: .readable(tz: nil, hasTZFILE: false))
        return (sim, restored)
    }

    // A trap in the fix suggested for Z5 (record the change at the next start when the zone differs
    // from the last one seen). The time of a change made while the tool was not running is not
    // known. Recorded with the time of the tool's start, every process that is running by then
    // looks older than the change - also one that was started after it. With the allowance for
    // apps restored at login such an app is then quit and reopened for nothing.
    //
    // Since fixed: a change noticed at start is recorded then, and a process that only may be in
    // the old zone is flagged, never quit by the tool on its own.
    func testZ5_aChangeNoticedAtToolStartNeverMakesTheToolQuitAnAppOnAGuess() {
        let run = restoredAfterAChangeTheToolDidNotSee()
        let sim = run.sim
        sim.state.lastSystemZone = "Asia/Tokyo"          // what the previous run saw last
        sim.start()
        sim.advance(30)
        XCTAssertEqual(sim.state.epochs.map(\.event), [.systemZone(from: "Asia/Tokyo", to: "America/New_York")])
        XCTAssertTrue(sim.terminated.isEmpty, "whether it was born before or after the change is not known")
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertEqual(sim.status(run.restored), .needsRelaunch, "it is flagged, and the user decides")
    }

    // A second trap, in the wording "emit carrierChanged before the first event": a planner step
    // that runs before `.toolStarted` evaluates every process on a state that `.toolStarted` then
    // resets. Here it starts an automatic repair, the start forgets the promise it made, and the
    // quit is sent a second time (two of the three starts the loop guard allows are used up).
    //
    // Since fixed: the change is recorded inside the step that notices it, so nothing runs ahead
    // of `.toolStarted`, and no automatic repair is started on such a guess in the first place.
    func testZ5_theChangeIsRecordedWithinTheStartItself() {
        let run = restoredAfterAChangeTheToolDidNotSee()
        let sim = run.sim
        sim.state.lastSystemZone = "Asia/Tokyo"
        let actions = step(sim, .toolStarted(afterCrash: false))
        XCTAssertEqual(sim.state.epochs.count, 1, "recorded once, by the start itself")
        XCTAssertTrue(terminates(in: actions).isEmpty)
        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertNil(sim.state.guardState.autoStarts[Sim.word])
        XCTAssertEqual(sim.state.lastSystemZone, "America/New_York")
    }

    // MARK: - Z11

    // Z11 does not need the master switch: any app without a rule that has an ordinary instance and
    // a foreign one carrying a zone gets the same dead button.
    func testBUG_Z11b_anAppWithoutARuleDoesNotOfferARestartTheEngineRefuses() {
        let sim = Sim()
        sim.start()
        sim.coldStart(viewer)                                                           // reads what every app reads
        sim.coldStart(viewer, tz: "Asia/Tokyo", parentIsLaunchd: false, extraArgs: foreignArgs)
        let rows = Planner.rows(sim.state, config: sim.config, world: sim.world)
        let offered = MenuModel.build(MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 0, following: false, rows: rows),
                                      language: .en).contains { $0.trailingCommand == .relaunch(viewer) }
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: viewer, urls: []))
        let refused = sim.reports.contains(AppReport(viewer, .nothingToRestart))
        XCTAssertFalse(offered && refused, "the menu offers 'Restart', the engine answers 'nothing to restart'")
    }

    // MARK: - Z13

    // Z13 without a foreign instance and without waiting for S6: the user clicks the Dock icon a
    // moment before `zonecloak open`. The process exists, the list of running apps does not show
    // it yet, so nothing holds the start back. LaunchServices hands the address to the instance
    // that is already starting; it has no TZ. The completion names it, it is older than the
    // request, and the engine reports the plain "delivered" ("handed to <app> (<wanted zone>)").
    func testBUG_Z13b_anAddressThatLandedOnAColdStartInTheWrongZoneIsNotReportedAsDelivered() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let issued = step(sim, userLaunch(Sim.chrome, urls: ["https://example.com/"]))
        let request = try XCTUnwrap(launchRequests(in: issued).first)
        let cold = add(sim, Sim.chrome, pid: 4242, start: sim.world.now - 0.3, env: .readable(tz: nil, hasTZFILE: false))
        sim.world.now += 0.2
        let completed = step(sim, .launchCompleted(bundleID: Sim.chrome, opID: request.opID, outcome: LaunchOutcome(key: cold)))
        XCTAssertEqual(sim.status(cold), .needsRelaunch)
        XCTAssertFalse(completed.contains(.report(AppReport(Sim.chrome, .delivered))),
                       "the address went to an instance that runs in the wrong zone")
    }

    // MARK: - Z15

    // Z15, next to the foreign instance: an ordinary cold start is adopted as the product of the
    // reopen even when its environment can be read and shows that it was started without the zone
    // the reopen passed. The label stays right (a readable environment outranks the ledger), but
    // the entry says "started by this tool with Asia/Tokyo" about a process that provably was not.
    //
    // Since fixed: a process whose readable environment contradicts what the reopen passed is
    // not the product. It is the user's own start, and with the app running again the promise is moot.
    func testZ15_aColdStartWhoseEnvironmentShowsNoZoneIsNotTheProductOfTheReopen() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.chrome)
        sim.holdLaunches = true                         // the reopen is handed to the system and never happens
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(5)
        sim.advance(2)
        let cold = sim.coldStart(Sim.chrome, notify: false)     // the user starts it from the Dock: no TZ, readable
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertNil(sim.state.ledger[cold], "the tool did not start this process")
        XCTAssertEqual(sim.status(cold), .needsRelaunch)
        XCTAssertNil(sim.state.intents[Sim.chrome], "the app is running again: nothing is owed")
        sim.advance(30)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // MARK: - Z16

    // Z16 needs no failing launch either: the same app, stuck behind a dialog (Z4), has no row
    // for ten minutes. Nothing in the menu says that the tool quit it.
    func testBUG_Z16b_anAppWithoutARuleWhoseReopenIsOverdueHasARow() {
        let sim = Sim()
        sim.start()
        sim.coldStart(viewer, tz: "Asia/Tokyo")
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: viewer, urls: []))
        sim.advance(5)
        sim.advance(sim.config.timing.launchTimeout + 5)
        XCTAssertTrue(sim.instances(viewer).isEmpty)
        XCTAssertNotNil(sim.state.intents[viewer])
        XCTAssertEqual(Planner.rows(sim.state, config: sim.config, world: sim.world).map(\.bundleID), [viewer])
    }

    // MARK: - Z17

    // Z17 as the review describes it, driven by hand so that the first check stays unanswered.
    func testNOTE_Z17_aLateAnswerToAnEarlierExitCheckStartsTheHiddenInstance() {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.world.toolStart = sim.world.now
        XCTAssertTrue(step(sim, .toolStarted(afterCrash: false)).contains(.requestExitCheck(Sim.chrome)), "request 1")

        sim.world.now += 1
        let own = add(sim, Sim.chrome, pid: 901, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))
        _ = step(sim, .procsChanged)                    // the user starts the app ...
        sim.world.now += 1
        sim.world.procs.removeAll { $0.key == own }
        _ = step(sim, .procsChanged)                    // ... and quits it
        sim.world.now += sim.config.timing.keepWarmDelay + 1
        XCTAssertTrue(step(sim, .tick).contains(.requestExitCheck(Sim.chrome)), "request 2")

        // The answer to request 1 arrives: an echo made more than half a minute ago.
        let first = step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: true))
        XCTAssertEqual(launchRequests(in: first).map(\.hidden), [true], "taken for the answer to request 2")
        // The answer to request 2 says the exit is not confirmed: nobody is listening any more.
        let second = step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: false))
        XCTAssertTrue(launchRequests(in: second).isEmpty)
        XCTAssertNotNil(sim.state.pendingLaunches[Sim.chrome])
    }

    // MARK: - Found on the way

    // Plan section 9: "while a managed app runs with the wrong zone, the menu bar icon is in its
    // attention state"; plan section 12: the row shows the main instance and notes "N more
    // instances pending". When one instance of an app is right and another one of the tool's own
    // kind is wrong, the row is "active" with the note, and that is all: no restart is offered in
    // the row, "restart all pending" does not count the app, and the list the attention state is
    // derived from (rows that need a restart) does not contain it.
    func testBUG_anInstanceInTheWrongZoneNextToARightOneCanBeRestartedFromTheMenu() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.send(userLaunch(Sim.chrome))                // the tool's instance, in the right zone
        let second = sim.coldStart(Sim.chrome)          // `open -n`: an ordinary second instance, no TZ
        sim.advance(30)
        XCTAssertEqual(sim.status(second), .needsRelaunch)
        XCTAssertTrue(sim.terminated.isEmpty, "not the only instance: never repaired automatically")
        let row = sim.row(Sim.chrome)
        XCTAssertEqual(row.status, .active(.injected))
        XCTAssertEqual(row.pendingInstances, 1)

        let items = MenuModel.build(MenuInput(enabled: true, activeZone: "Asia/Tokyo", utcOffsetSeconds: 32400, following: false, rows: [row]),
                                    language: .en)
        XCTAssertTrue(items.contains { $0.trailingCommand == .relaunch(Sim.chrome) || $0.command == .relaunchAll },
                      "an instance is pending and nothing in the menu restarts it")
        XCTAssertEqual(Planner.pendingRelaunch(sim.state, config: sim.config, world: sim.world), [Sim.chrome])
    }
}

/// The same kind of probe one level up: the command handler with a simulated platform and real files.
final class ZonesVerifyServiceProbeTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!

    private let chrome = FakePlatform.chrome
    private let viewer = "com.example.Viewer"
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-verify-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        service = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = service.driver
        service.start()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func ask(_ command: CLICommand) -> CLIResponse? {
        var given: CLIResponse?
        service.handle(CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: command)) { given = $0 }
        return given
    }

    // Found on the way, seen from the command handler. Plan section 9: "while a managed app runs
    // with the wrong zone, the menu bar icon is in its attention state". The attention state is
    // derived from the status of the row, and the row of an app with one right and one wrong
    // instance is "active".
    func testBUG_theAttentionStateCoversAnInstanceInTheWrongZoneNextToARightOne() {
        XCTAssertEqual(ask(.setZone("Asia/Tokyo"))?.exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask"))?.exitCode, 0)
        XCTAssertEqual(ask(.open(app: chrome, urls: [], restart: false))?.exitCode, 0)
        platform.coldStart(chrome)                      // `open -n`: a second, ordinary instance without TZ
        let input = service.menuInput()
        XCTAssertEqual(input.rows.map(\.pendingInstances), [1])
        XCTAssertTrue(input.attention.contains(.wrongZoneRunning), "an instance of a managed app runs in the real zone")
        XCTAssertTrue(service.statusText().contains("[Restart]"), service.statusText())
    }

    // Z2 through the command handler, scope A, no hand-edited file. On a Mac whose own zone is UTC
    // the first-run configuration takes "UTC" as the manual zone (it changes nothing while it is
    // the system zone, so it is kept). When the system zone is changed later and no zone has been
    // chosen yet, "follow" asks for UTC, which can never be passed: a cold start is quit, comes
    // back unchanged and is still offered for a restart.
    func testBUG_Z2b_onAMacThatWasOnUTCAFollowAppIsNotQuitForAZoneThatCannotBePassed() {
        try? FileManager.default.removeItem(at: root)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-verify-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try? store.prepare()
        platform = FakePlatform()
        platform.systemZone = "UTC"
        host = FakeHost()
        host.platform = platform
        service = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = service.driver
        service.start()

        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "auto"))?.exitCode, 0)
        XCTAssertEqual(service.driver.config.manualZone, "UTC")
        platform.systemZone = "Asia/Tokyo"              // the Mac is given a real zone
        platform.advance(1)
        let cold = platform.coldStart(chrome)
        platform.advance(30)
        XCTAssertFalse(platform.terminated.contains(cold), "quit for a zone that is then not passed")
        XCTAssertFalse(platform.launches.contains { $0.environment.isEmpty }, "reopened exactly as it was")
        XCTAssertTrue(Planner.pendingRelaunch(service.driver.state, config: service.driver.config, world: service.driver.world).isEmpty,
                      service.statusText())
    }

    // Found on the way. Plan appendix A.2: the first-run configuration takes the system zone as
    // the manual zone, "that is, it changes nothing until the user sets a zone". The first command
    // that writes the configuration (here: a rule) saves that default. When the system zone changes
    // afterwards (a journey with automatic time zone), the saved default has become a target of its
    // own: apps that follow are flagged and, with automatic repair, quit and reopened to be pinned
    // to the zone the Mac used to be in - although no zone was ever chosen.
    func testBUG_theFirstRunDefaultChangesNothingUntilAZoneIsChosen() {
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "auto"))?.exitCode, 0)
        let before = platform.coldStart(chrome)
        platform.advance(30)
        XCTAssertTrue(platform.terminated.isEmpty)
        platform.quit(before)

        platform.systemZone = "Asia/Tokyo"              // the Mac travels; nobody has chosen a zone
        platform.advance(60)
        let cold = platform.coldStart(chrome)
        platform.advance(30)
        XCTAssertFalse(platform.terminated.contains(cold), "quit to be pinned to \(platform.launches.last?.environment["TZ"] ?? "-")")
        XCTAssertTrue(platform.launches.allSatisfy { $0.environment.isEmpty })
    }

    // Z16 from the menu, where nobody waits for an answer: the user restarts an app without a
    // rule from its "still has the old zone" row and the reopen fails. DESIGN section 3: a failed
    // reopen "is said out loud ... the app is never left closed silently". The outcome report has
    // no listener, the question has no consumer, and no row is left to show it.
    func testBUG_Z16c_aFailedReopenFromTheMenuIsShownSomewhere() {
        platform.install(viewer, name: "Viewer")
        platform.coldStart(viewer, tz: "Asia/Tokyo")
        XCTAssertTrue(service.statusText().contains("Viewer    still has the old zone    [Restart]"), service.statusText())
        var messages: [String] = []
        service.onMessage = { messages.append($0) }
        platform.nextLaunchError = "the application cannot be opened"
        service.perform(.relaunch(viewer))
        platform.advance(10)
        XCTAssertTrue(platform.instances(viewer).isEmpty)
        XCTAssertEqual(service.driver.state.intents[viewer]?.phase, .awaitingUser)
        XCTAssertTrue(service.statusText().contains("Viewer") || !messages.isEmpty,
                      "the tool quit the app, could not bring it back, and says nothing: \(service.statusText())")
    }
}
