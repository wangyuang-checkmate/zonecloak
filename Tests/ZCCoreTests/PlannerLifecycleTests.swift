import XCTest
@testable import ZCCore

/// Promises across a death of the tool, outcome reports, and the shutdown drain.
final class PlannerLifecycleTests: XCTestCase {

    private func userLaunch(_ b: BundleID, urls: [String] = []) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: [])
    }

    private func kinds(_ sim: Sim, _ b: BundleID) -> [AppReport.Kind] {
        sim.reports.filter { $0.bundleID == b }.map(\.kind)
    }

    private func phase(_ sim: Sim, _ b: BundleID) -> IntentPhase? { sim.state.intents[b]?.phase }

    // MARK: The reopen and a tool that dies

    /// Brings the app to the point where the reopen has been handed to the system but has not completed.
    private func reopenInFlight(unreadable: Bool = true) -> (sim: Sim, old: ProcKey) {
        let sim = Sim()
        if unreadable { sim.envUnreadable = [Sim.word] }
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        return (sim, old)
    }

    func testThePromiseStaysOnDiskUntilTheLaunchHasCompleted() {
        let run = reopenInFlight()
        guard case .launching(_, let tz)? = phase(run.sim, Sim.word) else { return XCTFail("expected a launch in flight") }
        XCTAssertEqual(tz, "Asia/Tokyo")
        XCTAssertNotNil(run.sim.state.persisted.intents[Sim.word], "a tool that dies now must still know it owes a reopen")
        XCTAssertEqual(run.sim.row(Sim.word).status, .relaunching)
        run.sim.holdLaunches = false
        run.sim.completeHeldLaunches()
        XCTAssertNil(phase(run.sim, Sim.word))
        XCTAssertEqual(run.sim.row(Sim.word).status, .active(.injected))
    }

    func testAReopenThatWentThroughWhileTheToolWasDeadIsRecognisedAsOurs() {
        let run = reopenInFlight()
        let sim = run.sim
        // The system finishes the launch on its own; the tool is gone and never hears the completion.
        sim.advance(2)
        let product = sim.coldStart(Sim.word, tz: "Asia/Tokyo", notify: false)
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertNil(phase(sim, Sim.word))
        XCTAssertEqual(sim.state.ledger[product]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected), "its environment cannot be read: the ledger is the only evidence")
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    func testAReopenThatNeverHappenedIsCarriedOutAfterTheToolComesBack() {
        let run = reopenInFlight()
        let sim = run.sim
        sim.advance(2)
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        sim.advance(5)
        XCTAssertEqual(sim.launches.count, 1, "the app the tool quit is reopened")
        XCTAssertEqual(sim.instances(Sim.word).count, 1)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertNil(phase(sim, Sim.word))
    }

    func testAnOldReopenThatNeverHappenedBecomesAQuestion() {
        let run = reopenInFlight()
        let sim = run.sim
        sim.advance(sim.config.timing.crashIntentGrace + 30)
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertTrue(sim.actions.contains(.askAboutIntent(Sim.word)))
    }

    func testAFailedReopenIsSaidOutLoudAndCanBeRetried() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.nextLaunchError = "the application cannot be opened"
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty)
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser, "the tool quit it and could not bring it back")
        XCTAssertTrue(kinds(sim, Sim.word).contains(.launchFailed("the application cannot be opened")))
        XCTAssertTrue(sim.actions.contains(.askAboutIntent(Sim.word)))
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)

        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.instances(Sim.word).count, 1)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testAfterACrashAPromiseWhoseAppNeverQuitGoesOnWaiting() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: ["https://example.com/"]))
        sim.advance(120)
        XCTAssertEqual(phase(sim, Sim.word), .waitingQuit)
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .waitingQuit, "the app is still running: there is nothing to ask")
        XCTAssertFalse(sim.actions.contains(.askAboutIntent(Sim.word)))
        sim.exit(old)
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.launches.first?.urls, [])
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testARestartPickedUpAfterACrashIsNotProofForAutomaticRepair() {
        let sim = Sim()
        sim.world.autoNeedsLocalProof = true
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.coldStart(Sim.chrome)
        sim.advance(30)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(1)      // the old instance has quit, the reopen is not due yet
        sim.holdLaunches = false
        sim.crashAndRestart()
        sim.advance(10)
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        XCTAssertFalse(sim.state.autoProven.contains("\(Sim.chrome)|26A1"))
    }

    // MARK: A launch that is overdue

    func testTheProductOfAnOverdueLaunchIsNotTakenForAColdStart() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.holdLaunches = true
        sim.completionFirst = false         // the process shows up before the completion does
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        sim.advance(sim.config.timing.launchTimeout + 5)
        XCTAssertTrue(kinds(sim, Sim.chrome).contains(.launchStalled))
        sim.holdLaunches = false
        sim.completeHeldLaunches()
        XCTAssertTrue(sim.terminated.isEmpty, "the watchdog must not quit the instance the dialog was holding back")
        let key = try XCTUnwrap(sim.instances(Sim.chrome).first).key
        XCTAssertEqual(sim.state.ledger[key]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    func testAnOverdueReopenLapsesWithItsPromise() {
        let run = reopenInFlight()
        let sim = run.sim
        sim.advance(sim.config.timing.launchTimeout + 5)
        XCTAssertEqual(sim.row(Sim.word).status, .notRunning)
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state))
        sim.advance(sim.config.timing.intentExpiry)
        XCTAssertNil(phase(sim, Sim.word))
        XCTAssertTrue(kinds(sim, Sim.word).contains(.abandoned(.expired)))
    }

    // MARK: Outcomes are said out loud

    func testStartingAnAppReportsWhatHappened() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        XCTAssertEqual(kinds(sim, Sim.chrome), [.launched])
        sim.clearActions()
        sim.send(userLaunch(Sim.chrome, urls: ["https://example.com/"]))
        XCTAssertEqual(kinds(sim, Sim.chrome), [.delivered], "the address went to the instance that runs in the right zone")
    }

    func testStartingAnAppThatRunsInTheWrongZoneIsRefusedAndReported() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.chrome)
        sim.clearActions()
        sim.send(userLaunch(Sim.chrome, urls: ["https://example.com/"]))
        XCTAssertEqual(kinds(sim, Sim.chrome), [.launchIgnored(.wrongZone)])
        XCTAssertTrue(sim.launches.isEmpty)
    }

    func testAskingTwiceReportsBusy() {
        let run = reopenInFlight()
        run.sim.clearActions()
        run.sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        run.sim.send(userLaunch(Sim.word))
        XCTAssertEqual(kinds(run.sim, Sim.word), [.launchIgnored(.busy), .launchIgnored(.busy)])
    }

    func testARestartWithNothingToRestartSaysSo() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        XCTAssertEqual(kinds(sim, Sim.chrome), [.nothingToRestart])
        sim.send(userLaunch(Sim.chrome))
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        XCTAssertEqual(kinds(sim, Sim.chrome), [.nothingToRestart], "the running instance already has the wanted zone")
        XCTAssertTrue(sim.terminated.isEmpty)
    }

    // Measured: a quit request that reaches an app while it is still starting can go nowhere
    // (Chrome on macOS 15 right after a cold start, Safari on macOS 27 in the self-check).
    func testAQuitRequestThatGotLostIsRepeated() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.losesQuitRequests[Sim.chrome] = 1
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(2)
        XCTAssertEqual(sim.terminated, [cold], "asked once, at once")
        XCTAssertEqual(sim.instances(Sim.chrome).map(\.key), [cold], "and nothing came of it")
        sim.advance(2)
        XCTAssertEqual(sim.terminated, [cold, cold], "asked again after three seconds")
        sim.advance(10)
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        XCTAssertNotEqual(sim.instances(Sim.chrome).first?.key, cold)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertEqual(sim.terminated.count, 2, "an app that is quitting is not asked a third time")
    }

    func testARepeatedRequestThatAQuittingAppNoLongerTakesIsNotARefusal() throws {
        // Measured (Edge on macOS 27.0.1): the app took a few seconds to quit, was asked again
        // meanwhile, and the system answered that second request with "not sent". The app was on
        // its way out. That is no refusal: the restart is as clean as any, and automatic repair
        // is not taken away from the app.
        let sim = Sim()
        sim.world.autoNeedsLocalProof = true
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let old = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty, "no proof on this system yet, so only a prompt")
        sim.quitDelay = 5
        sim.refusesRepeatedQuit = [Sim.chrome]
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(20)
        XCTAssertEqual(sim.terminated, [old, old], "asked, and once more three seconds later")
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertTrue(sim.state.autoDemoted.isEmpty, "the repeat that went nowhere is not held against the app")
        XCTAssertEqual(sim.state.autoProven, ["\(Sim.chrome)|26A1"], "a clean restart the user asked for")

        // And so the next cold start is repaired by itself.
        let own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.quitDelay = 0.5
        sim.refusesRepeatedQuit = []
        sim.exit(own)
        sim.advance(5)
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(10)
        XCTAssertEqual(sim.terminated.last, cold)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    func testAFirstRequestThatIsRefusedStillCountsWhenRepeatsFollow() {
        // The refusal of the first request is the one that says the app could not be asked.
        let sim = Sim()
        sim.world.autoNeedsLocalProof = true
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let old = sim.coldStart(Sim.chrome)
        sim.advance(30)
        sim.refusesQuit = [Sim.chrome]
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.send(.terminateRefused(old))
        sim.advance(4)
        XCTAssertEqual(sim.terminated, [old, old], "asked again all the same")
        sim.send(.terminateRefused(old))
        XCTAssertTrue(sim.state.autoDemoted.contains("\(Sim.chrome)|26A1"))
        sim.exit(old)
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1, "it is reopened once the user has quit it")
        XCTAssertTrue(sim.state.autoProven.isEmpty, "and that restart proves nothing")
    }

    func testAnAppThatWillNotQuitIsAskedThreeTimesThenLeftAlone() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.refusesQuit = [Sim.word]
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(1)
        XCTAssertEqual(sim.terminated, [old])
        sim.advance(3)
        XCTAssertEqual(sim.terminated, [old, old])
        sim.advance(7)
        XCTAssertEqual(sim.terminated, [old, old, old], "once more halfway through")
        sim.advance(60)
        XCTAssertEqual(sim.terminated.count, 3, "after the timeout nothing more is sent")
        XCTAssertEqual(sim.row(Sim.word).status, .waitingQuit)
        XCTAssertEqual(sim.instances(Sim.word).map(\.key), [old], "never forced")
    }

    func testWaitingCancellingAndExpiryAreReported() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word, Sim.chrome]
        sim.start()
        sim.coldStart(Sim.word)
        sim.coldStart(Sim.chrome)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(25)
        XCTAssertEqual(kinds(sim, Sim.word), [.waitingForQuit])
        sim.send(.userCancelRelaunch(Sim.word))
        XCTAssertEqual(kinds(sim, Sim.word), [.waitingForQuit, .abandoned(.cancelled)])
        sim.advance(sim.config.timing.intentExpiry)
        XCTAssertEqual(kinds(sim, Sim.chrome), [.waitingForQuit, .abandoned(.expired)])
    }

    func testAPowerOffReportsThePromisesItDrops() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.clearActions()
        sim.send(.powerOff)
        XCTAssertEqual(kinds(sim, Sim.word), [.abandoned(.powerOff)])
        XCTAssertTrue(sim.state.intents.isEmpty)
    }

    // MARK: Shutting down

    func testWhileShuttingDownNothingNewIsStartedButRestartsInFlightFinish() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertTrue(Planner.inFlight(sim.state))
        sim.send(.beginShutdown)
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(10)
        XCTAssertFalse(sim.terminated.contains(cold), "no automatic restart is started by a tool that is leaving")
        XCTAssertEqual(sim.status(cold), .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected), "the restart that was under way is finished")
        XCTAssertFalse(Planner.inFlight(sim.state))
    }

    // MARK: What reaches an app's environment

    func testOnlyAPlainZoneNameEverReachesAnEnvironment() {
        for bad in [":/etc/localtime", "GMT+8", "Asia/Tokyo;rm", "../../etc/passwd", ""] {
            let sim = Sim(manualZone: bad)
            sim.rule(Sim.chrome, .follow, enforce: .ask)
            sim.start()
            sim.send(userLaunch(Sim.chrome))
            XCTAssertEqual(sim.launches.count, 1, bad)
            XCTAssertEqual(sim.launches.first?.environment, [:], "a hand-edited value must not be passed on: \(bad.debugDescription)")
        }
    }
}
