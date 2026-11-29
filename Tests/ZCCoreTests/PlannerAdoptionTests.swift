import XCTest
@testable import ZCCore

/// What the tool takes for the product of a reopen that an earlier run handed to the system
/// (finding L2 of the lifecycle review, scenarios of the independent check).
///
/// The rule: the product started in the login session the reopen was made in, and before the
/// time a late completion would no longer be honoured. The bound is on the start of the process,
/// not on how long the tool was away.
final class PlannerAdoptionTests: XCTestCase {

    private func userLaunch(_ b: BundleID, urls: [String] = []) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: [])
    }

    private func kinds(_ sim: Sim, _ b: BundleID) -> [AppReport.Kind] {
        sim.reports.filter { $0.bundleID == b }.map(\.kind)
    }

    /// The app ran in the real zone, the user asked for a restart, it quit, and the reopen was
    /// handed to the system. The completion is outstanding. Returns the time of the hand-over.
    private func handedOver(_ b: BundleID, unreadable: Bool, enforce: Enforce = .ask,
                            prepare: (Sim) -> Void = { _ in }) -> (sim: Sim, since: Timestamp) {
        let sim = Sim()
        if unreadable { sim.envUnreadable = [b] }
        sim.rule(b, .follow, enforce: enforce)
        sim.start()
        prepare(sim)
        sim.coldStart(b, startedAgo: 100)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: b, urls: []))
        sim.advance(5)
        guard case .launching(let since, _)? = sim.state.intents[b]?.phase else {
            XCTFail("precondition: the reopen is in flight")
            return (sim, 0)
        }
        return (sim, since)
    }

    // MARK: Same login, long after the hand-over

    // The reopen DID go through after the tool died (the usual case: the system finishes what it
    // was handed). The user works on, quits the app hours later and starts it again from the
    // Dock. Only then is the tool started again. The instance it finds is not the one the reopen
    // made: that one is gone.
    func testAfterTheProductIsGoneALaterDockStartIsNotTheProduct() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        // The tool dies here. The system starts Word with the zone one second after it was asked.
        sim.world.now += 1
        let product = sim.coldStart(Sim.word, tz: "Asia/Tokyo", notify: false)
        // Two hours later the user quits Word, and a minute after that starts it from the Dock.
        sim.world.now += 7200
        sim.exit(product, notify: false)
        sim.world.now += 60
        let docked = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 600
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()

        XCTAssertGreaterThan(docked.start - run.since, sim.config.timing.intentExpiry, "precondition: long after the hand-over")
        XCTAssertNil(sim.state.ledger[docked], "the tool did not start this process; got \(String(describing: sim.state.ledger[docked]))")
        XCTAssertEqual(sim.status(docked), .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        XCTAssertNil(sim.state.intents[Sim.word], "the app is running again: nothing is owed")
        XCTAssertTrue(sim.terminated.isEmpty, "a rule that only asks")
        XCTAssertTrue(sim.launches.isEmpty)

        // What follows from the wrong entry: an address is handed to the instance in the real zone
        // and reported as delivered.
        sim.clearActions()
        sim.send(userLaunch(Sim.word, urls: ["https://example.com/"]))
        XCTAssertEqual(kinds(sim, Sim.word), [.launchIgnored(.wrongZone)], "nothing is handed to an instance in the wrong zone")
    }

    // The same, for a browser whose injection was verified earlier: the row then even says "verified".
    func testALaterDockStartOfAVerifiedBrowserIsNotShownAsVerified() {
        let run = handedOver(Sim.chrome, unreadable: true) { sim in
            sim.send(.verification(VerifyKey(bundleID: Sim.chrome, appVersion: "1.0", osBuild: "26A1", injection: .explicitEnv), .pass))
        }
        let sim = run.sim
        sim.world.now += 3600
        let docked = sim.coldStart(Sim.chrome, notify: false)
        sim.world.now += 3600
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertNil(sim.state.ledger[docked])
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch, "it was started from the Dock, without the zone")
    }

    // Control: the same Dock start with a tool that did NOT die. This is the behaviour the
    // restarted tool is measured against.
    func testTheToolThatStayedAliveDoesNotAdoptTheDockStartEither() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        sim.advance(1795)
        XCTAssertNil(sim.state.intents[Sim.word], "the promise lapsed after ten minutes")
        let docked = sim.coldStart(Sim.word)
        sim.advance(30)
        XCTAssertNil(sim.state.ledger[docked])
        XCTAssertEqual(sim.status(docked), .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
    }

    // MARK: The login boundary on its own (inside the ten minutes)

    // Power cut with the reopen in flight; the Mac is switched on again at once and somebody logs
    // in two and a half minutes after the hand-over. The system restores Word; the tool starts
    // with the login. The restored instance started inside ten minutes of the hand-over, so a
    // bound on the start time alone does not exclude it: only the login time does.
    func testAnInstanceOfALaterLoginIsNotTheProductEvenInsideTheTenMinutes() {
        let run = handedOver(Sim.word, unreadable: true, enforce: .auto)
        let sim = run.sim
        sim.world.procs = []
        sim.world.now += 150
        sim.world.loginTime = sim.world.now
        sim.world.now += 2
        let restored = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 35
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()

        XCTAssertLessThan(restored.start - run.since, sim.config.timing.intentExpiry, "precondition: inside the ten minutes")
        XCTAssertGreaterThan(sim.world.now - restored.start, sim.config.timing.repairWindow, "precondition: older than the repair window")
        XCTAssertNil(sim.state.ledger[restored], "a launch cannot outlive the session it was made in; got \(String(describing: sim.state.ledger[restored]))")
        XCTAssertEqual(sim.terminated, [restored], "restored at login, the tool started with the login: repaired")
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected), "after the repair it is the tool's own")
    }

    // The same boundary with a rule that only asks: nothing is quit, but the row must not claim "injected".
    func testAnInstanceOfALaterLoginIsFlaggedUnderARuleThatOnlyAsks() {
        let run = handedOver(Sim.word, unreadable: true, enforce: .ask)
        let sim = run.sim
        sim.world.procs = []
        sim.world.now += 150
        sim.world.loginTime = sim.world.now
        sim.world.now += 2
        let restored = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 35
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertNil(sim.state.ledger[restored])
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // MARK: The bounds, and what stays

    func testAStartElevenMinutesAfterTheHandOverIsNotAdopted() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        sim.world.now = run.since + 660
        let docked = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 60
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertNil(sim.state.ledger[docked])
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
    }

    func testWithAReadableEnvironmentALateStartIsNotAdopted() {
        let run = handedOver(Sim.word, unreadable: false)
        let sim = run.sim
        sim.world.now += 1800
        let docked = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 1800
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertNil(sim.state.ledger[docked])
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        XCTAssertNil(sim.state.intents[Sim.word])
    }

    // The known rest: inside the ten minutes and inside one login an ordinary start whose
    // environment cannot be read cannot be told from the product, and is taken for it.
    func testAStartThirtySecondsAfterTheHandOverCannotBeToldApart() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        sim.world.now = run.since + 30
        let docked = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 60
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertEqual(sim.state.ledger[docked]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // The true product is still recognised: it started a moment after the hand-over, and the tool
    // comes back a day later in the same login.
    func testTheTrueProductIsStillRecognisedAfterALongAbsence() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        sim.world.now += 1
        let product = sim.coldStart(Sim.word, tz: "Asia/Tokyo", notify: false)
        sim.world.now += 86_400
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertEqual(sim.state.ledger[product]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // No instance at all in the new login: the promise is still there to be asked about.
    func testAfterAPowerCutWithNothingRestoredTheUserIsAsked() {
        let run = handedOver(Sim.word, unreadable: true)
        let sim = run.sim
        sim.world.procs = []
        sim.world.now += 5000
        sim.world.loginTime = sim.world.now
        sim.world.now += 8
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertEqual(sim.state.intents[Sim.word]?.phase, .awaitingUser)
        XCTAssertTrue(sim.actions.contains(.askAboutIntent(Sim.word)))
        XCTAssertTrue(sim.launches.isEmpty)
    }
}
