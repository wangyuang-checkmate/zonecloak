import XCTest
@testable import ZCCore

/// One test per defect found in review. Each of these failed before its fix.
final class PlannerRegressionTests: XCTestCase {

    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequest(in actions: [Action]) -> LaunchRequest? {
        for action in actions {
            if case .launch(let request) = action { return request }
        }
        return nil
    }

    private func terminates(_ actions: [Action]) -> [ProcKey] {
        actions.compactMap { if case .terminate(let key) = $0 { return key } else { return nil } }
    }

    private func userLaunch(_ b: BundleID) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: [], args: [])
    }

    private let externalArgs = ["--user-data-dir=/tmp/x"]
    private let editor = "com.example.Editor"

    // MARK: The ledger and launches

    func testALaunchWhoseCallbackComesBeforeTheProcessListKeepsItsLedgerEntry() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.start()
        let request = try XCTUnwrap(launchRequest(in: step(sim, userLaunch(Sim.word))))
        // The callback names a process that the process list does not show yet.
        let born = ProcKey(pid: 7001, start: sim.world.now + 0.1)
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: request.opID, outcome: LaunchOutcome(key: born)))
        XCTAssertEqual(sim.state.ledger[born]?.tz, "Asia/Tokyo", "the entry must survive until the process shows up")

        sim.world.now += 0.2
        sim.world.procs.append(Proc(key: born, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        let produced = step(sim, .procsChanged)
        XCTAssertTrue(terminates(produced).isEmpty, "the tool must not quit what it has just started")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testALedgerEntryWhoseProcessNeverShowsUpIsDroppedAfterTheGrace() throws {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let request = try XCTUnwrap(launchRequest(in: step(sim, userLaunch(Sim.word))))
        let ghost = ProcKey(pid: 7002, start: sim.world.now + 0.1)
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: request.opID, outcome: LaunchOutcome(key: ghost)))
        XCTAssertNotNil(sim.state.ledger[ghost])
        sim.world.now += sim.config.timing.ledgerGrace + 1
        _ = step(sim, .tick)
        XCTAssertNil(sim.state.ledger[ghost])
    }

    func testALaunchThatNeverCompletesStopsBlockingTheApp() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.holdLaunches = true
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        XCTAssertEqual(sim.row(Sim.chrome).status, .relaunching)
        XCTAssertTrue(Planner.isBusy(Sim.chrome, sim.state))

        sim.advance(sim.config.timing.launchTimeout + 1)
        XCTAssertEqual(sim.row(Sim.chrome).status, .notRunning, "a launch stuck behind a dialog must not show as restarting for ever")
        XCTAssertFalse(Planner.isBusy(Sim.chrome, sim.state))
    }

    func testALateLaunchCompletionIsStillAdopted() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.holdLaunches = true
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        sim.advance(sim.config.timing.launchTimeout + 30)
        sim.holdLaunches = false
        sim.completeHeldLaunches()
        let key = try XCTUnwrap(sim.instances(Sim.chrome).first).key
        XCTAssertEqual(sim.state.ledger[key]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertTrue(sim.terminated.isEmpty)
    }

    // MARK: Logout window

    func testCleanShutdownIsTakenBackWhenTheLogoutWasCancelled() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        XCTAssertFalse(sim.state.cleanShutdown)
        sim.send(.powerOff)
        XCTAssertTrue(sim.state.cleanShutdown)
        sim.advance(sim.config.timing.powerOffResume + 1)
        XCTAssertFalse(sim.state.cleanShutdown, "the session is still here: a later crash must look like a crash")
    }

    func testCleanShutdownIsTakenBackAsSoonAsARestartBeginsAfterAPowerOff() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.send(.powerOff)
        sim.advance(20)
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertNotNil(sim.state.intents[Sim.word])
        XCTAssertFalse(sim.state.cleanShutdown, "with a promise pending, the state on disk must not claim a clean exit")
    }

    func testNoAutomaticRepairWhileALogoutMayBeInProgress() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.send(.powerOff)
        sim.advance(60)
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(5)
        XCTAssertTrue(sim.terminated.isEmpty, "quitting an app now would leave it closed until the window ends")
        XCTAssertEqual(sim.status(cold), .needsRelaunch)
        sim.advance(400)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.instances(Sim.chrome).map(\.key), [cold])
    }

    func testAUserRestartDuringTheLogoutWindowIsCarriedOutAtOnce() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.send(.powerOff)
        sim.advance(30)
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.instances(Sim.word).count, 1)
        XCTAssertNotEqual(sim.instances(Sim.word).first?.key, old)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testKeepWarmResumesAfterACancelledLogout() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(5)
        let warm = try XCTUnwrap(sim.instances(Sim.chrome).first).key
        sim.advance(600)
        sim.clearActions()
        sim.send(.powerOff)
        sim.advance(2)
        sim.exit(warm)
        sim.advance(200)
        XCTAssertTrue(sim.launches.isEmpty, "nothing is started while a logout may be in progress")
        sim.advance(200)
        XCTAssertEqual(sim.exitChecks, [Sim.chrome])
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1, "the session is still here, so keep-warm is back")
    }

    // MARK: Who gets quit

    func testAForeignInstanceIsNotQuitWhenTheMasterSwitchIsOff() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first).key
        let driven = sim.coldStart(Sim.chrome, tz: "Etc/UTC", parentIsLaunchd: false, extraArgs: externalArgs)
        sim.config.enabled = false
        sim.send(.configChanged)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [main])
        XCTAssertNotNil(sim.status(driven), "an instance somebody else drives is never quit")
    }

    func testAForeignInstanceIsNotQuitWhenVerificationFailed() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first).key
        let driven = sim.coldStart(Sim.chrome, parentIsLaunchd: false, extraArgs: externalArgs)
        sim.send(.verification(VerifyKey(bundleID: Sim.chrome, appVersion: "1.0", osBuild: "26A1", injection: .explicitEnv), .fail))
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty, "the main instance has the wanted zone and the other one is foreign")
        XCTAssertNotNil(sim.status(main))
        XCTAssertNotNil(sim.status(driven))
    }

    func testASoleForeignInstanceCanBeRestartedByTheUser() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let only = sim.coldStart(Sim.chrome, parentIsLaunchd: false, extraArgs: externalArgs)
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch)
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [only])
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    func testARestartWhoseQuitWasRefusedIsNotProofForAutomaticRepair() {
        let sim = Sim()
        sim.world.autoNeedsLocalProof = true
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let first = sim.coldStart(Sim.chrome)
        XCTAssertTrue(sim.terminated.isEmpty, "no proof on this system yet")
        sim.advance(30)
        sim.refusesQuit = [Sim.chrome]
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.send(.terminateRefused(first))
        sim.advance(5)
        sim.exit(first)         // the user quits it by hand, still inside the quit timeout
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertFalse(sim.state.autoProven.contains("\(Sim.chrome)|26A1"), "a refused quit is the opposite of a clean restart")
        XCTAssertTrue(sim.state.autoDemoted.contains("\(Sim.chrome)|26A1"))
    }

    func testAddressesAreDroppedWhenTheQuitTimesOut() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: ["https://example.com/"]))
        sim.advance(25)
        XCTAssertEqual(sim.row(Sim.word).status, .waitingQuit)
        sim.exit(old)
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1, "the app is still reopened")
        XCTAssertEqual(sim.launches.first?.urls, [], "but whoever passed the address has been told it was dropped")
    }

    // MARK: A promise left over from a crash

    private func withOldPromise() -> Sim {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        let t = sim.world.now
        sim.state.intents[Sim.word] = Intent(createdAt: t - 300, bundlePath: Sim.path(Sim.word), source: .manual,
                                             phase: .reopening(at: t - 297), victims: [ProcKey(pid: 77, start: t - 5000)])
        sim.state.cleanShutdown = false
        sim.start(afterCrash: true)
        return sim
    }

    func testAnOldPromiseIsKeptByTheRestartButton() {
        let sim = withOldPromise()
        XCTAssertEqual(sim.state.intents[Sim.word]?.phase, .awaitingUser)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertNil(sim.state.intents[Sim.word])
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testAnOldPromiseEndsWhenTheUserStartsTheAppThroughTheTool() {
        let sim = withOldPromise()
        sim.send(userLaunch(Sim.word))
        sim.advance(5)
        XCTAssertNil(sim.state.intents[Sim.word])
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertTrue(Planner.pendingRelaunch(sim.state, config: sim.config, world: sim.world).isEmpty)
    }

    func testAnOldPromiseEndsWhenTheAppIsRunningAgainAnyway() {
        let sim = withOldPromise()
        let own = sim.coldStart(Sim.word)
        sim.advance(1)
        XCTAssertNil(sim.state.intents[Sim.word], "the question is moot once the app is back")
        XCTAssertEqual(sim.status(own), .needsRelaunch)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [own], "and the restart button works on the instance that is there")
    }

    func testAnOldPromiseExpires() {
        let sim = withOldPromise()
        sim.advance(sim.config.timing.intentExpiry + 1)
        XCTAssertNil(sim.state.intents[Sim.word])
        XCTAssertEqual(sim.row(Sim.word).status, .notRunning)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // MARK: System zone changes

    /// Enters scope C with the two notifications in either order.
    private func enterScopeC(configFirst: Bool) -> (sim: Sim, word: ProcKey, chrome: ProcKey, other: ProcKey, notes: ProcKey) {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let word = sim.coldStart(Sim.word)
        let chrome = sim.coldStart(Sim.chrome)
        let other = sim.coldStart(editor)
        let notes = sim.coldStart(Sim.notes)
        sim.advance(100)
        sim.world.systemZone = "Asia/Tokyo"
        sim.config.homeZone = "Asia/Shanghai"
        let change = Event.carrierChanged(.systemZone(from: "Asia/Shanghai", to: "Asia/Tokyo"))
        if configFirst {
            sim.config.carrier = .system
            sim.send(change)
        } else {
            sim.send(change)
            sim.config.carrier = .system
            sim.send(.configChanged)
        }
        return (sim, word, chrome, other, notes)
    }

    func testEnteringScopeCGivesTheSameResultWhicheverNotificationComesFirst() {
        for configFirst in [true, false] {
            let run = enterScopeC(configFirst: configFirst)
            let label = "configFirst=\(configFirst)"
            // Started before the change and not known to follow it live: still has the old zone.
            XCTAssertEqual(run.sim.status(run.word), .needsRelaunch, label)
            XCTAssertEqual(run.sim.status(run.other), .stale, label)
            XCTAssertEqual(run.sim.state.epochs.count, 1, label)
        }
    }

    func testAppsShownToFollowASystemZoneChangeNeedNoRestart() {
        let run = enterScopeC(configFirst: true)
        // Experiment S10: Chromium, Firefox, Safari and Apple's own apps follow the change while running.
        XCTAssertEqual(run.sim.status(run.chrome), .active(.presumed))
        XCTAssertEqual(run.sim.status(run.notes), .unmanaged)
    }

    func testInScopeAAChangeOfTheSystemZoneIsRecordedButMarksNothingStale() {
        let sim = Sim()
        sim.start()
        let other = sim.coldStart(editor)
        sim.advance(100)
        sim.world.systemZone = "Asia/Tokyo"
        sim.send(.carrierChanged(.systemZone(from: "Asia/Shanghai", to: "Asia/Tokyo")))
        XCTAssertEqual(sim.state.epochs.count, 1, "the change is a fact worth keeping for a later switch to scope C")
        XCTAssertEqual(sim.status(other), .unmanaged)
        XCTAssertTrue(sim.row(editor).status == .unmanaged)
    }

    // MARK: Zone names

    func testAnAliasOfTheWantedZoneIsTheWantedZone() {
        let sim = Sim(manualZone: "Asia/Kolkata")
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let p = sim.coldStart(Sim.chrome, tz: "Asia/Calcutta")
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(p), .active(.injected))
        XCTAssertFalse(Planner.hasWrongZoneInstance(Sim.chrome, sim.state, sim.config, sim.world))
    }
}
