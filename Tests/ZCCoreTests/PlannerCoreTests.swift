import XCTest
@testable import ZCCore

/// The basic flows of the engine: a tool launch, an automatic repair of a cold start,
/// a restart that has to wait for the user, and the loop guard.
final class PlannerCoreTests: XCTestCase {

    func testToolLaunchIsLedgeredAndActive() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.send(.userLaunch(bundleID: Sim.chrome, bundlePath: Sim.path(Sim.chrome), urls: ["https://example.com/"], args: []))

        XCTAssertEqual(sim.launches.count, 1)
        let request = sim.launches[0]
        XCTAssertEqual(request.environment, ["TZ": "Asia/Tokyo", "__XPC_TZ": "Asia/Tokyo"])
        XCTAssertFalse(request.newInstance)
        XCTAssertEqual(request.urls, ["https://example.com/"])
        // A fresh start does not ask Chromium to restore the last session.
        XCTAssertFalse(request.arguments.contains(Planner.restoreSessionFlag))

        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        XCTAssertEqual(sim.state.ledger.count, 1)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertTrue(sim.terminated.isEmpty)
    }

    func testColdStartOutsideTheToolIsRepairedOnce() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let cold = sim.coldStart(Sim.chrome)

        // The planner asks the cold instance to quit, and the intent is persisted before that.
        XCTAssertEqual(sim.terminated, [cold])
        let persistIndex = sim.actions.firstIndex(of: .persist)
        let terminateIndex = sim.actions.firstIndex(of: .terminate(cold))
        XCTAssertNotNil(persistIndex)
        XCTAssertNotNil(terminateIndex)
        XCTAssertLessThan(persistIndex!, terminateIndex!)
        XCTAssertEqual(sim.row(Sim.chrome).status, .relaunching)

        sim.advance(10)

        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.launches[0].environment["TZ"], "Asia/Tokyo")
        XCTAssertTrue(sim.launches[0].arguments.contains(Planner.restoreSessionFlag))
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        XCTAssertNotEqual(sim.instances(Sim.chrome)[0].key, cold)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertTrue(sim.state.intents.isEmpty)
        // The reopened instance is the tool's own: it is never "repaired" again.
        sim.advance(120)
        XCTAssertEqual(sim.terminated.count, 1)
    }

    func testAskModeOnlyFlagsAColdStart() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.advance(30)

        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
    }

    func testOldProcessIsNeverRepairedAutomatically() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        // Seen for the first time when it is already a minute old (for example the rule was just added).
        sim.coldStart(Sim.chrome, startedAgo: 60)
        sim.advance(30)

        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch)
    }

    func testManualRestartWaitsForAnAppThatRefusesToQuit() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertEqual(sim.terminated, [old])

        sim.advance(25)
        XCTAssertEqual(sim.row(Sim.word).status, .waitingQuit)
        // Within the quit timeout the same graceful request was repeated twice (a request can get
        // lost in an app that is busy). Once the tool is waiting, nothing more is ever sent, and
        // nothing is launched while the app is still running.
        XCTAssertEqual(sim.terminated, [old, old, old])
        sim.advance(60)
        XCTAssertEqual(sim.terminated, [old, old, old])
        XCTAssertTrue(sim.launches.isEmpty)

        // The user quits the app themselves: it comes back with the zone.
        sim.exit(old)
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    func testWaitingIntentExpires() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(700)

        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        // After expiry, the user quitting the app does not make the tool reopen it.
        sim.exit(old)
        sim.advance(30)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    func testAppThatRespawnsItselfEndsPaused() {
        let sim = Sim()
        sim.rule(Sim.probe, .follow, enforce: .auto)
        sim.respawnsClean = [Sim.probe]
        sim.start()
        sim.coldStart(Sim.probe)
        sim.advance(60)

        // Two automatic attempts, then the guard refuses the third.
        XCTAssertEqual(sim.terminated.count, 2)
        XCTAssertTrue(sim.state.guardState.paused.contains(Sim.probe))
        XCTAssertEqual(sim.row(Sim.probe).status, .paused)
        // The tool never launched anything on top of the self-started instance.
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertEqual(sim.instances(Sim.probe).count, 1)

        sim.advance(600)
        XCTAssertEqual(sim.terminated.count, 2)
    }

    func testZoneChangeNeverRestartsAutomatically() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.config.syncEnabled = true
        sim.start()
        sim.send(.userLaunch(bundleID: Sim.chrome, bundlePath: Sim.path(Sim.chrome), urls: [], args: []))
        sim.advance(4)
        sim.send(.syncCommitted("America/Los_Angeles"))
        sim.advance(120)

        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.chrome).target, "America/Los_Angeles")
    }
}
