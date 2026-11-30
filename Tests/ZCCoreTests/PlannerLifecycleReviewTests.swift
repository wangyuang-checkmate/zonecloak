import XCTest
@testable import ZCCore

/// Results of the review of the engine's lifecycle logic.
///
/// The tests named `test<id>_...` each pin one finding of that review (the id is the one used in
/// the review report and in docs/DESIGN.md); each failed before its fix. The other tests pin
/// behaviour that the design asks for and that had no test.
final class PlannerLifecycleReviewTests: XCTestCase {

    // MARK: Helpers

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

    private func reportKinds(_ actions: [Action], _ b: BundleID) -> [AppReport.Kind] {
        actions.compactMap { if case .report(let r) = $0, r.bundleID == b { return r.kind } else { return nil } }
    }

    private func wake(_ actions: [Action]) -> Timestamp? {
        for action in actions {
            if case .wake(let at) = action { return at }
        }
        return nil
    }

    /// Word was running in the wrong zone, the user asked for a restart, Word quit, and the reopen
    /// has been handed to the system. Its completion is outstanding: the launch hangs.
    private func reopenInFlight(unreadable: Bool = true, enforce: Enforce = .ask) -> (sim: Sim, old: ProcKey) {
        let sim = Sim()
        if unreadable { sim.envUnreadable = [Sim.word] }
        sim.rule(Sim.word, .follow, enforce: enforce)
        sim.start()
        let old = sim.coldStart(Sim.word, startedAgo: 100)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        return (sim, old)
    }

    /// The tool dies and comes back after `downtime` seconds, during which `meanwhile` happens.
    private func dieAndComeBack(_ sim: Sim, after downtime: Double, meanwhile: () -> Void = {}) {
        sim.world.now += downtime / 2
        meanwhile()
        sim.world.now += downtime / 2
        sim.clearActions()
        sim.crashAndRestart()
    }

    /// A promise from an earlier run that is too old to be completed silently.
    private func withOldPromise(_ sim: Sim, _ b: BundleID) {
        let t = sim.world.now
        sim.state.intents[b] = Intent(createdAt: t - 300, bundlePath: Sim.path(b), source: .manual,
                                      phase: .reopening(at: t - 297), victims: [ProcKey(pid: 77, start: t - 5000)])
        sim.state.cleanShutdown = false
    }

    // MARK: - Defects

    // L1. Design, section 3: "a launch whose callback has not come after 60 s no longer blocks its
    // app". After the timeout the tool itself says so: `isBusy` is false and the row offers to
    // start the app. The promise of the overdue reopen lingers (ten minutes), and a request for
    // that app replaces it instead of being refused as "busy".

    func testL1_anAppWhoseReopenIsOverdueCanBeStartedThroughTheTool() {
        let run = reopenInFlight(unreadable: false)
        let sim = run.sim
        sim.advance(sim.config.timing.launchTimeout + 5)
        XCTAssertTrue(kinds(sim, Sim.word).contains(.launchStalled))
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state), "precondition: the tool says it is not busy with the app")
        XCTAssertEqual(sim.row(Sim.word).status, .notRunning, "precondition: the menu offers to start the app")

        sim.clearActions()
        sim.holdLaunches = false
        sim.send(userLaunch(Sim.word))
        XCTAssertFalse(kinds(sim, Sim.word).contains(.launchIgnored(.busy)), "the app is closed and nothing is under way")
        XCTAssertEqual(sim.launches.count, 1, "the start the user asked for is carried out")
        XCTAssertEqual(sim.instances(Sim.word).count, 1)
    }

    func testL1_anInstanceThatShowsUpWhileAReopenIsOverdueCanBeRestarted() {
        let run = reopenInFlight(unreadable: false)
        let sim = run.sim
        sim.advance(sim.config.timing.launchTimeout + 5)
        // The user gives up waiting and starts the app from the Dock; it runs in the real zone.
        let docked = sim.coldStart(Sim.word)
        sim.advance(30)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch, "precondition: the menu offers to restart it")
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state))

        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertFalse(kinds(sim, Sim.word).contains(.launchIgnored(.busy)))
        XCTAssertEqual(sim.terminated, [docked], "the restart the user asked for is carried out")
    }

    // L2. Design, section 3: when the tool died while a reopen was in flight, "the new instance, if
    // it is already running, is entered in the ledger; if not, the reopen is repeated". Not ANY
    // instance that started after the hand-over is that new instance: one that started long
    // after it, one that was started in somebody's own way, and one of a later login are not.
    // (More of the same in PlannerAdoptionTests.)

    func testL2_anInstanceStartedAnHourAfterTheHandOverIsNotAdopted() {
        let run = reopenInFlight(unreadable: true)
        let sim = run.sim
        // The tool dies; the launch never happens. An hour later the user starts Word from the Dock.
        var docked = ProcKey(pid: 0, start: 0)
        dieAndComeBack(sim, after: 3600) { docked = sim.coldStart(Sim.word, notify: false) }

        XCTAssertNil(sim.state.ledger[docked], "started half an hour after the tool died: not the product of that launch")
        XCTAssertEqual(sim.status(docked), .needsRelaunch, "it runs in the real zone and its environment cannot be read")
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch, "the menu must not say \"in effect, injected\"")
    }

    func testL2_anInstanceRestoredAtALaterLoginIsRepairedAndNotAdopted() {
        let run = reopenInFlight(unreadable: true, enforce: .auto)
        let sim = run.sim
        // The power is cut while the reopen is in flight. Later somebody logs in, the system
        // restores Word, and the tool starts with the login.
        sim.world.procs = []
        sim.world.now += 5000
        sim.world.loginTime = sim.world.now
        sim.world.now += 2
        let restored = sim.coldStart(Sim.word, notify: false)
        sim.world.now += 6
        sim.clearActions()
        sim.crashAndRestart()

        XCTAssertNil(sim.state.ledger[restored], "a launch cannot outlive the session it was made in")
        XCTAssertNotEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertEqual(sim.terminated, [restored], "an app the system restored at login is repaired when the tool starts with the login")
    }

    func testL2_aForeignInstanceIsNotAdoptedAndTheAppTheToolQuitComesBack() {
        let run = reopenInFlight(unreadable: true)
        let sim = run.sim
        // The tool dies; the launch never happens. A test driver starts a Word of its own.
        var driven = ProcKey(pid: 0, start: 0)
        sim.holdLaunches = false
        dieAndComeBack(sim, after: 30) {
            driven = sim.coldStart(Sim.word, parentIsLaunchd: false, extraArgs: ["--user-data-dir=/tmp/driver"], notify: false)
        }
        sim.advance(10)

        XCTAssertNil(sim.state.ledger[driven], "somebody else's child process is not a launch of the tool")
        XCTAssertEqual(sim.launches.count, 1, "the app the tool quit is not running: the reopen is repeated")
        XCTAssertEqual(sim.instances(Sim.word).count, 2)

        // And an instance somebody else drives must never become one the tool quits.
        sim.config.manualZone = "America/Los_Angeles"
        sim.send(.configChanged)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertFalse(sim.terminated.contains(driven), "an external instance is never quit")
    }

    // L3 was not a defect (see docs/DESIGN.md, section 3): a cancel, like a resume, is answered
    // from the phase of the promise, which alone decides it; nobody waits for a report. What a
    // user sees of it is pinned in ServiceTests (the answer to `cancel` in every stage, and a
    // cancel from the menu that does not answer somebody else's command).

    // L4. A power-off drops every promise and says "abandoned". A reopen that was already handed
    // to the system cannot be taken back: it goes through all the same, so nothing is said at
    // the power-off and its completion reports what became of it.

    func testL4_aReopenInFlightAtAPowerOffReportsOnlyWhatBecomesOfIt() throws {
        for unreadable in [false, true] {
            let sim = reopenInFlight(unreadable: unreadable).sim
            guard case .launching? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is with the system") }
            XCTAssertNotNil(sim.state.pendingLaunches[Sim.word], "precondition: its completion is outstanding")
            sim.clearActions()
            sim.send(.powerOff)
            XCTAssertNil(phase(sim, Sim.word), "the promise is dropped all the same")
            XCTAssertEqual(kinds(sim, Sim.word), [], "nothing was given up: the launch cannot be taken back")
            sim.advance(2)
            sim.holdLaunches = false
            sim.completeHeldLaunches()
            sim.advance(30)
            XCTAssertEqual(kinds(sim, Sim.word), [.launched], "environment unreadable: \(unreadable)")
            let key = try XCTUnwrap(sim.instances(Sim.word).first).key
            XCTAssertEqual(sim.state.ledger[key]?.tz, "Asia/Tokyo", "the product is the tool's own")
            XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
            XCTAssertTrue(sim.terminated.isEmpty, "and is not quit again")
            XCTAssertTrue(sim.launches.isEmpty, "nor started a second time")
        }
    }

    func testL4_aReopenThatFailsAfterAPowerOffSaysSoAndAsksNothing() throws {
        let sim = reopenInFlight(unreadable: false).sim
        let reopen = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        sim.clearActions()
        sim.send(.powerOff)
        sim.send(.launchCompleted(bundleID: Sim.word, opID: reopen.opID, outcome: LaunchOutcome(key: nil, error: "cancelled")))
        XCTAssertEqual(kinds(sim, Sim.word), [.launchFailed("cancelled")])
        XCTAssertFalse(sim.actions.contains(.askAboutIntent(Sim.word)), "a logout is under way: nothing is asked")
        XCTAssertNil(phase(sim, Sim.word))
    }

    // The control: during the wait before the reopen there is something to give up, and it is said.
    func testL4_aPowerOffDuringTheWaitBeforeTheReopenStillSaysAbandoned() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(1)
        guard case .reopening? = phase(sim, Sim.word) else { return XCTFail("precondition: waiting before the reopen") }
        sim.clearActions()
        sim.send(.powerOff)
        sim.advance(30)
        XCTAssertEqual(kinds(sim, Sim.word), [.abandoned(.powerOff)])
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty)
    }

    // L5. Design, section 3: of a promise left over from a crash, "the user is asked only when the
    // app is no longer there". When the app is running again, the promise ends with a report and
    // no question: at the start of the tool, and when a reopen fails while the app runs again.

    func testL5_noQuestionIsAskedAboutAnAppThatIsRunningAgain() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        withOldPromise(sim, Sim.word)
        // The user started Word again long before the tool came back.
        sim.coldStart(Sim.word, startedAgo: 200, notify: false)
        sim.start(afterCrash: true)
        XCTAssertNil(phase(sim, Sim.word), "precondition: the promise is moot")
        XCTAssertFalse(sim.actions.contains(.askAboutIntent(Sim.word)), "there is nothing to ask: the app is running")
        XCTAssertEqual(kinds(sim, Sim.word), [.abandoned(.alreadyRunning)], "the promise ends with a word, not silently")
    }

    func testL5_aFailedReopenAsksNothingAboutAnAppThatIsRunningAgain() throws {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.holdLaunches = true                     // the reopen hangs behind a system dialog
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        let reopen = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        let again = sim.coldStart(Sim.word)         // the user starts Word from the Dock
        sim.advance(4)
        sim.clearActions()
        sim.send(.launchCompleted(bundleID: Sim.word, opID: reopen.opID, outcome: LaunchOutcome(key: nil, error: "cancelled")))
        XCTAssertNil(phase(sim, Sim.word))
        XCTAssertFalse(sim.actions.contains(.askAboutIntent(Sim.word)))
        XCTAssertEqual(kinds(sim, Sim.word), [.launchFailed("cancelled"), .abandoned(.alreadyRunning)])
        XCTAssertEqual(sim.instances(Sim.word).map(\.key), [again])
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // The control: an instance somebody else drives is not the app the tool quit, so the question stays.
    func testL5_theQuestionStaysWhenOnlySomebodyElsesInstanceRuns() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        withOldPromise(sim, Sim.word)
        sim.coldStart(Sim.word, parentIsLaunchd: false, extraArgs: ["--user-data-dir=/tmp/driver"], startedAgo: 200, notify: false)
        sim.start(afterCrash: true)
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        XCTAssertEqual(sim.actions.filter { $0 == .askAboutIntent(Sim.word) }.count, 1)
        XCTAssertTrue(kinds(sim, Sim.word).isEmpty)
    }

    // L6. Plan, section 9, `open --restart`: the addresses are delivered once the reopen has
    // succeeded, or the caller is told that they were dropped. A restart request that answers a
    // pending question carries its addresses like any other.

    func testL6_addressesGivenWithARestartThatAnswersAQuestionAreDelivered() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        withOldPromise(sim, Sim.word)
        sim.start(afterCrash: true)
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: ["https://example.com/"]))
        sim.advance(5)
        XCTAssertEqual(kinds(sim, Sim.word), [.launched])
        XCTAssertEqual(sim.launches.first?.urls, ["https://example.com/"], "reported as launched, so the address has to be there")
    }

    // L7. While a launch is overdue, a second launch of the same app can be under way, and the
    // two must not get mixed up. Whether a completion belongs to the reopen in flight is said by
    // the launch the completion is for, not by the phase of the promise: the late failure of an
    // older launch is not the failure of the reopen. And when the system starts the app only
    // once, both completions name that process and each rewrites its ledger entry: with an
    // environment that cannot be read, the zone the tool believes the process has is the zone of
    // whichever completion came last.

    func testL7_theLateFailureOfAnOlderLaunchIsNotTheFailureOfTheReopen() throws {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        // A start that hangs behind a system dialog; after the timeout it no longer blocks the app.
        sim.holdLaunches = true
        sim.send(userLaunch(Sim.word))
        let first = try XCTUnwrap(sim.launches.first)
        sim.advance(sim.config.timing.launchTimeout + 5)
        // Word gets started some other way, in the real zone; the user restarts it through the tool.
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        guard case .launching? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        let reopen = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        XCTAssertNotEqual(reopen.opID, first.opID)

        // Now somebody dismisses the old dialog: the first launch reports its failure.
        sim.clearActions()
        sim.send(.launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: nil, error: "cancelled")))
        XCTAssertEqual(sim.state.pendingLaunches[Sim.word]?.opID, reopen.opID, "precondition: the reopen is still in flight")
        guard case .launching? = phase(sim, Sim.word) else {
            return XCTFail("the reopen has not failed; its promise is now \(String(describing: phase(sim, Sim.word)))")
        }
        XCTAssertFalse(sim.actions.contains(.askAboutIntent(Sim.word)), "nothing went wrong with the reopen")
    }

    func testL7_whenTwoLaunchesEndInOneProcessNothingIsClaimedAboutItsZone() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        // A start with Asia/Tokyo that hangs behind a system dialog; after the timeout it no longer blocks the app.
        var produced = step(sim, userLaunch(Sim.word))
        let first = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(first.environment["TZ"], "Asia/Tokyo")
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        // The zone is changed, and the user asks for the app again.
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        produced = step(sim, userLaunch(Sim.word))
        let second = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(second.environment["TZ"], "America/Los_Angeles")

        // Somebody answers the dialog. The system starts the app once, for the request it had
        // first, and hands the second open to that instance. Both launches complete with it.
        sim.world.now += 2
        let only = ProcKey(pid: 7100, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: only)))
        sim.world.now += 0.1
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: only)))

        // The process was given Asia/Tokyo; the wanted zone is America/Los_Angeles. Whatever the
        // tool makes of two launches and one process, it must not call that "in effect".
        XCTAssertNotEqual(sim.state.ledger[only]?.tz, "America/Los_Angeles")
        XCTAssertEqual(sim.status(only), .needsRelaunch)
    }

    // The same after the older launch has been given up for good (ten minutes without a
    // completion): the system can still go through with it, and when it does only then, the
    // process it makes is named by the completion of a newer launch as well. Found by the random
    // driver (seed 501253 with short time constants and no deaths of the tool).

    func testL7_aLaunchGivenUpLongAgoIsStillAPossibleMakerOfTheProcess() throws {
        for lapsedCompletesFirst in [true, false] {
            let sim = Sim()
            sim.envUnreadable = [Sim.word]
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.start()
            var produced = step(sim, userLaunch(Sim.word))
            let first = try XCTUnwrap(launchRequests(produced).first)
            XCTAssertEqual(first.environment["TZ"], "Asia/Tokyo")
            // The open hangs behind a system dialog for longer than a late completion is honoured.
            sim.world.now += sim.config.timing.intentExpiry + 30
            _ = step(sim, .tick)
            XCTAssertTrue(sim.state.lateLaunches.isEmpty, "precondition: the launch is no longer waited for")
            sim.config.manualZone = "America/Los_Angeles"
            _ = step(sim, .configChanged)
            produced = step(sim, userLaunch(Sim.word))
            let second = try XCTUnwrap(launchRequests(produced).first)
            XCTAssertEqual(second.environment["TZ"], "America/Los_Angeles")

            // Now somebody answers the dialog: the system starts the app, for the request it had first.
            sim.world.now += 0.2
            let only = ProcKey(pid: 7200, start: sim.world.now)
            sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                        extraArgs: [], env: .unreadable))
            sim.world.now += 0.5
            let order = lapsedCompletesFirst ? [first.opID, second.opID] : [second.opID, first.opID]
            for opID in order {
                _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: opID, outcome: LaunchOutcome(key: only)))
                sim.world.now += 0.3
            }
            _ = step(sim, .procsChanged)
            XCTAssertNil(sim.state.ledger[only], "which of the two launches made it is not known (given up first: \(lapsedCompletesFirst))")
            XCTAssertEqual(sim.status(only), .needsRelaunch, "given up first: \(lapsedCompletesFirst)")
        }
    }

    // And a launch that was given up does not cast doubt on a later one for ever: once its own
    // completion has come (here: a failure), it is no possible maker any more.
    func testL7_aLaunchGivenUpLongAgoIsForgottenOnceItHasCompleted() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let first = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += sim.config.timing.intentExpiry + 30
        _ = step(sim, .tick)
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        // The dialog is dismissed: the old launch reports that it failed.
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: nil, error: "cancelled")))
        let second = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += 0.2
        let made = ProcKey(pid: 7300, start: sim.world.now)
        sim.world.procs.append(Proc(key: made, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.5
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: made)))
        XCTAssertEqual(sim.state.ledger[made]?.tz, "America/Los_Angeles")
        XCTAssertEqual(sim.status(made), .active(.injected))
    }

    // L8. The tool quits the user's instance and reopens it while only instances of somebody
    // else are left. Even when those happen to have the wanted zone, the open asks for a new
    // instance: otherwise it lands on one of them, the outcome is reported as "delivered", and
    // the instance the tool quit never comes back.

    func testL8_aReopenIsNotLeftToAnInstanceOfSomebodyElseInTheRightZone() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let main = sim.coldStart(Sim.chrome)
        // Two instances a test driver runs, started from a shell that has the wanted zone.
        let first = sim.coldStart(Sim.chrome, tz: "Asia/Tokyo", parentIsLaunchd: false, extraArgs: ["--user-data-dir=/tmp/a"])
        let second = sim.coldStart(Sim.chrome, tz: "Asia/Tokyo", parentIsLaunchd: false, extraArgs: ["--user-data-dir=/tmp/b"])
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [main])

        // (Giving the reopen up as "already running" would leave the user's own instance closed.)
        XCTAssertEqual(sim.launches.count, 1, "the app the tool quit is reopened")
        XCTAssertEqual(sim.launches.first?.newInstance, true, "only instances of somebody else are left: the open must ask for a new one")
        XCTAssertEqual(Set(sim.instances(Sim.chrome).map(\.key)).subtracting([first, second]).count, 1,
                       "the instance the tool quit is back")
    }

    // L9. After a death of the tool, the product of the reopen that was in flight is recognised
    // only if the process list already shows it at the very first step. If it shows up a moment
    // later, the repeated open lands on it, nothing is recorded, and with an unreadable
    // environment the tool takes its own product for a cold start and quits it again.

    func testL9_theProductOfAReopenThatShowsUpAfterTheRestartIsNotQuitAgain() throws {
        let run = reopenInFlight(unreadable: true, enforce: .auto)
        let sim = run.sim
        guard case .launching(let since, _)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        // The system started Word for that open a moment after it was asked to; the tool is
        // killed and started again before the process list shows the new process.
        let product = ProcKey(pid: 7001, start: since + 0.2)
        XCTAssertLessThan(sim.world.now - since, 2)
        sim.state = try XCTUnwrap(EngineState(persisted: sim.state.persisted))
        sim.world.toolStart = sim.world.now
        var produced = step(sim, .toolStarted(afterCrash: true))
        let repeated = try XCTUnwrap(launchRequests(produced).first, "precondition: nothing is running, so the reopen is repeated")

        // LaunchServices has that app in hand already: the second open joins the first.
        sim.world.now += 0.4
        sim.world.procs.append(Proc(key: product, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: product)))
        sim.world.now += 0.1
        produced += step(sim, .procsChanged)

        XCTAssertTrue(terminations(produced).isEmpty, "the tool must not quit the instance it has just reopened")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // L10 (hardening; the documents are silent). A deadline is tested with the expression its
    // wake-up is computed with (now >= since + limit). Tested by subtracting (now - since >= limit),
    // a tick that arrives exactly at the requested time could find the deadline "not reached yet"
    // when the sum is not exact, and the next wake-up was a whole watchdog period away. Real
    // timers fire late by more than the rounding error; a simulated clock, as in these tests, does not.

    func testL10_aDeadlineReachedExactlyAtItsWakeUpIsNotMissed() throws {
        let sim = Sim()
        sim.config.timing.launchTimeout = 2.6
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        var produced = step(sim, userLaunch(Sim.word))
        let asked = try XCTUnwrap(wake(produced), "the planner asks to be woken for the launch timeout")
        XCTAssertEqual(asked, sim.world.now + 2.6)
        // The timer fires exactly when it was asked to.
        sim.world.now = asked
        produced = step(sim, .tick)
        XCTAssertEqual(reportKinds(produced, Sim.word), [.launchStalled], "this is the moment the planner asked to be woken for")
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state), "otherwise the app stays blocked for a whole watchdog period more")
    }

    // MARK: - Behaviour that had no test

    // Plan, section 9, tool start: the age limit of automatic repair is relaxed once, and only
    // when the tool itself started within two minutes of the login, to cover the apps the system
    // restored before the tool was running.

    func testAppsRestoredAtLoginAreRepairedWhenTheToolStartsWithTheLogin() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.world.loginTime = sim.world.now - 40
        let restored = sim.coldStart(Sim.chrome, startedAgo: 35, notify: false)
        let asked = sim.coldStart(Sim.word, startedAgo: 35, notify: false)
        sim.start()
        XCTAssertEqual(sim.terminated, [restored], "35 s old, but restored at login before the tool was there")
        XCTAssertEqual(sim.status(asked), .needsRelaunch, "a rule that only asks stays a rule that only asks")
        sim.advance(10)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    func testTheAgeLimitIsNotRelaxedWhenTheToolStartsLongAfterTheLogin() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.world.loginTime = sim.world.now - sim.config.timing.loginGrace - 1
        let old = sim.coldStart(Sim.chrome, startedAgo: 35, notify: false)
        sim.start()
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(old), .needsRelaunch)
    }

    func testTheAgeLimitIsRelaxedOnlyForTheFirstLookAround() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.world.loginTime = sim.world.now - 40
        sim.start()
        sim.advance(5)
        // Reported late: it started with the login, but the tool only hears of it now.
        let late = sim.coldStart(Sim.chrome, startedAgo: 40)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty, "after the first look around, only a process younger than 10 s is repaired")
        XCTAssertEqual(sim.status(late), .needsRelaunch)
    }

    func testAnAppThatPredatesTheLoginRecordIsNotRepairedAtStart() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.world.loginTime = sim.world.now - 40
        let older = sim.coldStart(Sim.chrome, startedAgo: 400, notify: false)
        sim.start()
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(older), .needsRelaunch)
    }

    // Design, section 3: the third automatic repair of one app within five minutes is refused and
    // the app is paused. The count is part of what is saved, so a tool that dies in between does
    // not start counting afresh.

    func testTheLoopGuardCountsAcrossADeathOfTheTool() {
        let sim = Sim()
        sim.rule(Sim.probe, .follow, enforce: .auto)
        sim.start()
        for _ in 0..<2 {
            let cold = sim.coldStart(Sim.probe)
            XCTAssertEqual(sim.terminated.last, cold)
            sim.advance(8)
            let reopened = sim.instances(Sim.probe)
            XCTAssertEqual(reopened.count, 1)
            sim.exit(reopened[0].key)
            sim.advance(20)
        }
        XCTAssertEqual(sim.terminated.count, 2)
        sim.crashAndRestart()
        sim.clearActions()
        let third = sim.coldStart(Sim.probe)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty, "the third repair inside five minutes is refused, also after a restart of the tool")
        XCTAssertTrue(sim.state.guardState.paused.contains(Sim.probe))
        XCTAssertEqual(sim.row(Sim.probe).status, .paused)
        XCTAssertEqual(sim.status(third), .needsRelaunch)

        sim.send(.userResume(Sim.probe))
        XCTAssertFalse(sim.state.guardState.paused.contains(Sim.probe))
        let fourth = sim.coldStart(Sim.probe)
        XCTAssertFalse(sim.terminated.contains(fourth), "not the only instance")
        sim.exit(third)
        sim.exit(fourth)
        let fifth = sim.coldStart(Sim.probe)
        XCTAssertEqual(sim.terminated, [fifth], "after the user resumed it, repair works again")
    }

    func testTheLoopGuardForgetsRepairsOlderThanItsWindow() {
        let sim = Sim()
        sim.rule(Sim.probe, .follow, enforce: .auto)
        sim.start()
        var repaired = 0
        for _ in 0..<4 {
            let cold = sim.coldStart(Sim.probe)
            if sim.terminated.last == cold { repaired += 1 }
            sim.advance(8)
            for p in sim.instances(Sim.probe) { sim.exit(p.key) }
            sim.advance(sim.config.timing.guardWindow / 2)
        }
        XCTAssertEqual(repaired, 4, "never three repairs inside one window")
        XCTAssertFalse(sim.state.guardState.paused.contains(Sim.probe))
    }

    // Design, section 3: the promise is on disk before any quit is sent, and before the reopen is
    // handed to the system; a restart sends each victim one quit request and nothing after it.

    func testEveryStepOfARestartSavesBeforeItActs() throws {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let old = sim.coldStart(Sim.word)

        var produced = step(sim, .userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertEqual(produced.first, .persist)
        XCTAssertEqual(terminations(produced), [old])
        XCTAssertEqual(sim.state.persisted.intents[Sim.word]?.victims, [old], "the promise is in what was saved")
        XCTAssertEqual(wake(produced), sim.world.now + 3, "woken to repeat the request if nothing has come of it")

        sim.world.now += 1
        sim.world.procs = []
        produced = step(sim, .procsChanged)
        XCTAssertEqual(produced.first, .persist)
        let due = sim.world.now + sim.config.timing.reopenDelay
        XCTAssertEqual(phase(sim, Sim.word), .reopening(at: due))
        XCTAssertEqual(wake(produced), due, "woken for the reopen")
        XCTAssertTrue(launchRequests(produced).isEmpty, "not before the delay has passed")

        sim.world.now = due
        produced = step(sim, .tick)
        XCTAssertEqual(produced.first, .persist)
        let request = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(sim.state.persisted.intents[Sim.word]?.phase, .launching(since: due, tz: "Asia/Tokyo"),
                       "the promise is still on disk while the launch is in flight")
        XCTAssertEqual(wake(produced), due + sim.config.timing.launchTimeout, "woken for the launch timeout")
        XCTAssertTrue(terminations(produced).isEmpty)

        let born = ProcKey(pid: 4711, start: due + 0.3)
        sim.world.now = due + 0.5
        sim.world.procs = [Proc(key: born, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                extraArgs: [], env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))]
        produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: request.opID, outcome: LaunchOutcome(key: born)))
        XCTAssertEqual(produced.first, .persist)
        XCTAssertEqual(reportKinds(produced, Sim.word), [.launched])
        XCTAssertNil(sim.state.persisted.intents[Sim.word], "kept, so the promise is gone")
        XCTAssertNotNil(sim.state.persisted.ledger.first { $0.key == born })
        XCTAssertEqual(wake(produced), sim.world.now + sim.config.timing.observeInterval, "nothing but the watchdog is left to wait for")
    }

    func testAStepThatChangesNothingSavesNothing() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.world.now += 5
        let produced = step(sim, .tick)
        XCTAssertFalse(produced.contains(.persist))
        XCTAssertEqual(produced.count, 1, "only the next wake-up")
        XCTAssertEqual(wake(produced), sim.world.now + sim.config.timing.observeInterval)
    }

    // Design, section 3: after a power-off notification the promises are dropped; an app that was
    // asked to quit and then does quit is not reopened, also when the logout is cancelled.

    func testAnAppThatQuitsAfterAPowerOffIsNotReopened() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.quitDelay = 4
        sim.start()
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(1)
        sim.clearActions()
        sim.send(.powerOff)
        XCTAssertEqual(kinds(sim, Sim.word), [.abandoned(.powerOff)])
        XCTAssertTrue(sim.state.persisted.intents.isEmpty)
        XCTAssertTrue(sim.state.persisted.cleanShutdown)
        sim.advance(sim.config.timing.powerOffResume + 60)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty, "it quit as it was asked to")
        XCTAssertTrue(sim.launches.isEmpty, "and reopening it could have held up the logout")
        XCTAssertEqual(sim.row(Sim.word).status, .notRunning)
    }

    func testAStartOrRestartRequestEndsTheLogoutWindow() {
        for restart in [false, true] {
            let sim = Sim()
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.start()
            sim.send(.powerOff)
            sim.advance(30)
            let waiting = sim.coldStart(Sim.chrome)
            XCTAssertTrue(sim.terminated.isEmpty, "a logout may be in progress")
            sim.exit(waiting)
            // Somebody is at the keyboard, so no logout is in progress, whatever becomes of the request.
            sim.send(restart ? .userRelaunch(bundleID: Sim.word, urls: []) : userLaunch(Sim.word))
            sim.clearActions()
            let cold = sim.coldStart(Sim.chrome)
            XCTAssertEqual(sim.terminated, [cold], "restart request: \(restart)")
        }
    }

    // Design, section 3: a tool that is asked to quit finishes the restarts under way and starts
    // no automatic one. It does not wait for what may never come.

    func testAToolThatIsLeavingWaitsForARestartButNotForAnAppThatWillNotQuit() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.chrome]
        sim.quitDelay = 2
        sim.start()
        sim.coldStart(Sim.word)
        sim.coldStart(Sim.chrome)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.send(.beginShutdown)
        XCTAssertTrue(Planner.inFlight(sim.state))
        sim.advance(1)
        XCTAssertTrue(Planner.inFlight(sim.state), "Word is being quit")
        sim.advance(3)
        XCTAssertTrue(Planner.inFlight(sim.state), "Word has quit and is about to be reopened")
        sim.advance(4)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertTrue(Planner.inFlight(sim.state), "Chrome has been asked to quit and may still do so")
        sim.advance(sim.config.timing.quitTimeout)
        XCTAssertEqual(sim.row(Sim.chrome).status, .waitingQuit)
        XCTAssertFalse(Planner.inFlight(sim.state), "an app that waits for the user does not keep the tool from leaving")
    }

    func testAToolThatIsLeavingDoesNotWaitForAnOverdueLaunch() {
        let run = reopenInFlight(unreadable: false)
        let sim = run.sim
        sim.send(.beginShutdown)
        XCTAssertTrue(Planner.inFlight(sim.state))
        sim.advance(sim.config.timing.launchTimeout + 1)
        XCTAssertFalse(Planner.inFlight(sim.state))
    }

    // Design, section 3: a ledger entry survives for 30 s without its process being in the list.
    // The key is the pid together with the start time, so such an entry cannot lend the tool's
    // name to a later process that got the same pid.

    func testADeadEntryInsideItsGraceDoesNotCoverAProcessThatReusesThePid() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.start()
        sim.send(userLaunch(Sim.word))
        let own = try XCTUnwrap(sim.instances(Sim.word).first).key
        sim.advance(5)
        // Word crashes; the entry of the dead process is still inside its grace.
        sim.exit(own)
        XCTAssertNotNil(sim.state.ledger[own], "precondition: the entry is kept for the grace period")
        sim.clearActions()
        // The user starts Word from the Dock and the kernel hands out the same pid again.
        sim.world.now += 1
        let reused = ProcKey(pid: own.pid, start: sim.world.now)
        sim.world.procs.append(Proc(key: reused, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.send(.procsChanged)
        XCTAssertNil(sim.state.ledger[reused])
        XCTAssertTrue(Planner.isOrdinaryStart(sim.world.procs[0]))
        XCTAssertEqual(sim.terminated, [reused], "a cold start outside the tool, whatever its pid")
        sim.advance(sim.config.timing.ledgerGrace)
        XCTAssertNil(sim.state.ledger[own], "and the dead entry goes when its grace is over")
    }

    // Design, section 3: a late completion is honoured, but not for ever. When the promise of an
    // overdue reopen lapses, so does the memory of the launch.

    func testACompletionThatComesAfterThePromiseHasLapsedIsNotHonoured() throws {
        let run = reopenInFlight(unreadable: true)
        let sim = run.sim
        let pending = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        sim.advance(sim.config.timing.intentExpiry + 1)
        XCTAssertNil(phase(sim, Sim.word))
        XCTAssertTrue(sim.state.lateLaunches.isEmpty, "nothing is remembered for ever")
        XCTAssertEqual(kinds(sim, Sim.word), [.launchStalled, .abandoned(.expired)])

        sim.clearActions()
        let born = ProcKey(pid: 4712, start: sim.world.now)
        sim.world.procs.append(Proc(key: born, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.send(.launchCompleted(bundleID: Sim.word, opID: pending.opID, outcome: LaunchOutcome(key: born)))
        XCTAssertNil(sim.state.ledger[born])
        XCTAssertTrue(kinds(sim, Sim.word).isEmpty, "no second outcome for a restart that was already reported as given up")
    }

    // Plan, section 13, the rule for systems above what was tested: a quit that timed out takes
    // automatic repair away from the app, and one clean restart the user asks for gives it back.

    func testAQuitThatTimesOutDemotesTheAppAndACleanManualRestartRestoresIt() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.coldStart(Sim.chrome, startedAgo: 60)
        sim.refusesQuit = [Sim.chrome]
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(sim.config.timing.quitTimeout + 1)
        XCTAssertEqual(kinds(sim, Sim.chrome), [.waitingForQuit])
        XCTAssertTrue(sim.state.autoDemoted.contains("\(Sim.chrome)|26A1"))
        sim.send(.userCancelRelaunch(Sim.chrome))
        for p in sim.instances(Sim.chrome) { sim.exit(p.key) }

        // A cold start is no longer repaired by itself.
        sim.refusesQuit = []
        sim.clearActions()
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(cold), .needsRelaunch)

        // The user restarts it, it quits at once, it comes back: that is the proof.
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertFalse(sim.state.autoDemoted.contains("\(Sim.chrome)|26A1"))
        XCTAssertTrue(sim.state.autoProven.contains("\(Sim.chrome)|26A1"))
        for p in sim.instances(Sim.chrome) { sim.exit(p.key) }
        sim.clearActions()
        let next = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [next], "automatic repair is back")
    }

    // Design, section 3: outcomes are said out loud. Somebody who starts the app again while the
    // tool waits to reopen it gets the restart answered with "already running", once.

    func testARestartOvertakenByTheUserIsReportedOnce() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: ["https://example.com/"]))
        sim.advance(1)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty)
        let again = sim.coldStart(Sim.word)
        sim.advance(30)
        XCTAssertEqual(kinds(sim, Sim.word), [.abandoned(.alreadyRunning)])
        XCTAssertTrue(sim.launches.isEmpty, "the address is not handed to an instance in the wrong zone")
        XCTAssertEqual(sim.status(again), .needsRelaunch)
    }
}
