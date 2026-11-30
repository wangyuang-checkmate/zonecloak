import XCTest
@testable import ZCCore

/// What the check of the engine review added: things that review did not report, and variants
/// of its tests that separate what that round added from what was there before. The tests
/// named after a finding (V1, V2, V9) failed on the code that had taken the review in.
final class EngineVerifyTests: XCTestCase {

    // MARK: Helpers (as in PlannerLifecycleReviewTests)

    private func userLaunch(_ b: BundleID, urls: [String] = []) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: [])
    }

    private func kinds(_ sim: Sim, _ b: BundleID) -> [AppReport.Kind] {
        sim.reports.filter { $0.bundleID == b }.map(\.kind)
    }

    private func phase(_ sim: Sim, _ b: BundleID) -> IntentPhase? { sim.state.intents[b]?.phase }

    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequests(_ actions: [Action]) -> [LaunchRequest] {
        actions.compactMap { if case .launch(let r) = $0 { return r } else { return nil } }
    }

    private func reportKinds(_ actions: [Action], _ b: BundleID) -> [AppReport.Kind] {
        actions.compactMap { if case .report(let r) = $0, r.bundleID == b { return r.kind } else { return nil } }
    }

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

    // MARK: - V1. A process that two launches with different zones ended in is said to be
    // "in effect" when the zone now wanted happens to be the one a plain start reads.
    //
    // Design, section 3 (rule of L7): "这个进程不记入台账、不声称“已生效”". The planner removes the
    // ledger entry and marks the process as contested; from then on `actual` falls back to
    // "what a plain start reads" (the system zone), exactly as for a process nobody knows
    // anything about. When the user has meanwhile gone back to the real zone for that app, that
    // fallback IS the target: the row says "in effect", the restart button has nothing to
    // restart, and the process may well be running with the zone of the first launch.

    func testV1_aProcessTwoLaunchesEndedInIsNotSaidToBeInEffect() throws {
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
        // The user decides that Word is to keep the real zone, and asks for the app again.
        sim.config.rules[Sim.word] = Rule(mode: .real, enforce: .ask)
        _ = step(sim, .configChanged)
        produced = step(sim, userLaunch(Sim.word))
        let second = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(second.environment, [:], "precondition: the real zone needs nothing in the environment")

        // Somebody answers the dialog. The system starts the app once, for the request it had
        // first (Asia/Tokyo), and hands the second open to that instance. Both complete with it.
        sim.world.now += 2
        let only = ProcKey(pid: 7100, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: only)))
        sim.world.now += 0.1
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: only)))
        _ = step(sim, .procsChanged)
        XCTAssertTrue(sim.state.contested.contains(only), "precondition: the planner knows that it does not know")
        XCTAssertNil(sim.state.ledger[only])

        if case .active(let evidence)? = sim.status(only) {
            XCTFail("\"in effect (\(evidence))\" is said of a process that one of two launches started with Asia/Tokyo")
        }
        if case .active = sim.row(Sim.word).status { XCTFail("the row says in effect") }
        // And the user has no way to act on it: a restart finds nothing to restart.
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertFalse(kinds(sim, Sim.word).contains(.nothingToRestart),
                       "the only thing that would settle the zone, a restart, is answered with \"nothing to restart\"")
    }

    /// What is not known stays not known when the tool is quit and started again: the same
    /// process is not shown as in effect an hour later because nobody remembers the doubt.
    func testV1_whatIsNotKnownAboutAProcessSurvivesARestartOfTheTool() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        var produced = step(sim, userLaunch(Sim.word))
        let first = try XCTUnwrap(launchRequests(produced).first)
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        sim.config.rules[Sim.word] = Rule(mode: .real, enforce: .ask)
        _ = step(sim, .configChanged)
        produced = step(sim, userLaunch(Sim.word))
        let second = try XCTUnwrap(launchRequests(produced).first)
        sim.world.now += 2
        let only = ProcKey(pid: 7110, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: only)))
        sim.world.now += 0.1
        produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: only)))
        XCTAssertTrue(sim.state.contested.contains(only), "precondition: not known")
        XCTAssertTrue(sim.state.persisted.contested.contains(only), "and saved as such")

        // The tool is quit, and started again an hour later.
        _ = step(sim, .powerOff)
        sim.world.now += 3600
        let saved = try StateCoding.decode(PersistedState.self, from: StateCoding.encode(sim.state.persisted))
        sim.state = try XCTUnwrap(EngineState(persisted: saved))
        sim.world.toolStart = sim.world.now
        _ = step(sim, .toolStarted(afterCrash: false))
        _ = step(sim, .procsChanged)
        if case .active(let evidence)? = sim.status(only) {
            XCTFail("after a restart of the tool the same process is \"in effect (\(evidence))\"")
        }
        // A state written before this was saved reads as before.
        XCTAssertEqual(try StateCoding.decode(PersistedState.self, from: Data("{\"schemaVersion\":1}".utf8)).contested, [])
        // And the mark goes with the process.
        sim.world.procs.removeAll { $0.key == only }
        sim.world.now += sim.config.timing.intentExpiry + 1
        _ = step(sim, .procsChanged)
        XCTAssertFalse(sim.state.contested.contains(only))
    }

    // MARK: - V2. Whether two launches "carried different zones" is decided by comparing the
    // names as strings. One zone has several names (Planner.swift: "Never compare zone names as
    // strings"); both names of Kyiv are in the system's own list (design, section 5, S2c).

    func testV2_twoLaunchesWithTwoNamesOfOneZoneAreNotADispute() throws {
        let sim = Sim(manualZone: "Europe/Kyiv")
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        var produced = step(sim, userLaunch(Sim.word))
        let first = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(first.environment["TZ"], "Europe/Kyiv")
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        // The same zone under its other name (the one Chrome reports).
        sim.config.manualZone = "Europe/Kiev"
        XCTAssertTrue(Planner.same("Europe/Kyiv", "Europe/Kiev"), "precondition: one zone")
        _ = step(sim, .configChanged)
        produced = step(sim, userLaunch(Sim.word))
        let second = try XCTUnwrap(launchRequests(produced).first)
        XCTAssertEqual(second.environment["TZ"], "Europe/Kiev")

        sim.world.now += 2
        let only = ProcKey(pid: 7150, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: only)))
        sim.world.now += 0.1
        let said = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: only))), Sim.word)
        _ = step(sim, .procsChanged)

        XCTAssertFalse(sim.state.contested.contains(only), "whichever of the two launches made the process, its zone is Kyiv")
        XCTAssertFalse(said.contains(.misdelivered), "reported as landed in another zone: \(said)")
        XCTAssertEqual(sim.status(only), .active(.injected))
    }

    // MARK: - V4. Finding E4 of the review, with the part that this round added on its own.
    //
    // The review's test for "a repeat with another zone" lets the process start AFTER the
    // repeat was issued; that test fails without `PendingLaunch.earliest` too. Here the first
    // hand-over's product started half a second BEFORE the user answered and is not listed yet:
    // only `earliest` (the L9 fix) makes the repeat claim it, and it claims it with its own zone.

    func testV4_aRepeatDoesNotClaimWhatStartedBeforeItWithItsOwnZone() throws {
        let sim = reopenInFlight(unreadable: true)
        guard case .launching(_, let passed)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        XCTAssertEqual(passed, "Asia/Tokyo")
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        // The system goes through with the launch it was handed (Asia/Tokyo). The list does not show it yet.
        sim.world.now += 30
        let product = ProcKey(pid: 7450, start: sim.world.now)
        sim.world.now += 0.5
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        XCTAssertEqual(repeated.environment["TZ"], "America/Los_Angeles")
        XCTAssertLessThan(product.start, sim.world.now, "precondition: the process is older than the repeat")
        sim.world.now += 0.3
        sim.world.procs.append(Proc(key: product, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: product)))
        _ = step(sim, .procsChanged)

        XCTAssertNotEqual(sim.state.ledger[product]?.tz, "America/Los_Angeles",
                          "a launch cannot have given its zone to a process that started before the launch was issued")
        XCTAssertNotEqual(sim.status(product), .active(.injected), "\"in effect\" for a process started with Asia/Tokyo")
    }

    // MARK: - V5. Finding E2 of the review, in the form a bounded fix can meet: a launch that
    // was given up can have made ONE process. Once a later launch has been disputed on its
    // account, the next restart of the app is the user's way out, and it has to work.

    func testV5_aGivenUpLaunchDisputesOneProcessNotEveryRestartAfterIt() {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.holdLaunches = true
        sim.send(userLaunch(Sim.word))
        sim.advance(sim.config.timing.intentExpiry + 30)
        XCTAssertEqual(sim.state.lapsedLaunches.count, 1, "precondition: the launch has been given up and is remembered")
        sim.holdLaunches = false
        sim.config.manualZone = "America/Los_Angeles"
        sim.send(.configChanged)
        sim.advance(3600)

        sim.send(userLaunch(Sim.word))
        sim.advance(10)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch, "precondition: the first start after it is disputed, by design")
        // The user does what the menu says.
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(30)
        XCTAssertEqual(sim.launches.last?.environment["TZ"], "America/Los_Angeles")
        XCTAssertEqual(kinds(sim, Sim.word), [.launched], "the restart the menu asked for")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected), "and Word still \"needs a restart\"")
    }

    // MARK: - Finding E5 of the review, with a simulator that gives a bare start what the session
    // holds (design, section 5, S4: an app started without an environment reads the session's
    // variable). An app without a rule that is restarted while the login session holds a zone
    // for a moment used to come back with that zone either way, passed or inherited. Its reopen
    // now waits until the variable is gone, for a bounded time.

    func testAnAppWithoutARuleIsNotReopenedWhileTheSessionHoldsAZoneForAMoment() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let stale = sim.coldStart(Sim.word, tz: "Asia/Tokyo")           // no rule, still carries a zone
        XCTAssertEqual(sim.status(stale), .stale)
        sim.world.sessionZone = "Europe/Berlin"                         // the self-check's seconds
        sim.world.sessionZoneIsTransient = true
        sim.send(.carrierChanged(.sessionSet("Europe/Berlin")))
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty, "Word has quit and is not reopened while the variable is there")
        sim.world.sessionZone = nil
        sim.world.sessionZoneIsTransient = false
        sim.send(.carrierChanged(.sessionUnset))
        sim.advance(10)
        let back = sim.instances(Sim.word).first
        XCTAssertNotNil(back, "Word is back once the variable is gone")
        XCTAssertEqual(back?.env, .readable(tz: nil, hasTZFILE: false), "and carries no zone of its own")
        XCTAssertEqual(sim.row(Sim.word).status, .unmanaged)
    }

    /// The hold has a bound: a variable that is not taken back does not keep the app closed.
    func testAnAppWithoutARuleIsReopenedAllTheSameWhenTheVariableStays() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, tz: "Asia/Tokyo")
        sim.world.sessionZone = "Europe/Berlin"
        sim.world.sessionZoneIsTransient = true
        sim.send(.carrierChanged(.sessionSet("Europe/Berlin")))
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(60)
        XCTAssertEqual(sim.instances(Sim.word).count, 1, "Word is back although the variable is still there")
        XCTAssertNil(sim.state.intents[Sim.word])
    }

    // MARK: - What the random driver reported at seed 3149009414 (short time constants), where
    // the planner was right and the driver's rule was not. The first repeat of a handed-over
    // reopen fails, the user answers the question, and the SECOND repeat lands on the product
    // of the first hand-over. The planner keeps a hand-over for as long as the promise lives.

    func testASecondRepeatStillTakesTheProductOfTheFirstHandOver() throws {
        let sim = reopenInFlight(unreadable: true, enforce: .auto)
        guard case .launching(let since, _)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        // The tool dies right after the hand-over and is back half a second later: the reopen is repeated.
        sim.world.now = since + 0.5
        sim.state = try XCTUnwrap(EngineState(persisted: sim.state.persisted))
        sim.world.toolStart = sim.world.now
        let first = try XCTUnwrap(launchRequests(step(sim, .toolStarted(afterCrash: true))).first)
        // The system goes through with the launch it was handed first; the list does not show the process yet.
        let product = ProcKey(pid: 7700, start: since + 0.6)
        // The repeat fails (the driver: "cannot be opened"); the user is asked, and answers.
        sim.world.now = since + 0.7
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: nil, error: "cannot be opened")))
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        sim.world.now = since + 1.7
        let second = try XCTUnwrap(launchRequests(step(sim, .userRelaunch(bundleID: Sim.word, urls: []))).first)
        sim.world.now = since + 2.2
        sim.world.procs.append(Proc(key: product, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        var produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: product)))
        produced += step(sim, .procsChanged)

        XCTAssertEqual(reportKinds(produced, Sim.word), [.launched], "it is the tool's own launch that made this process")
        XCTAssertEqual(sim.state.ledger[product]?.tz, "Asia/Tokyo")
        XCTAssertTrue(produced.allSatisfy { if case .terminate = $0 { return false } else { return true } })
    }

    // MARK: - What settles a claim: a launch that asked for a new instance, and a process that
    // shows the zone it was started with. (The last check before the prerelease: the rule held
    // in neither order of the two completions.)

    /// A start with Asia/Tokyo hangs past the launch timeout. Somebody else's instance appears.
    /// The user changes the zone and starts the app again: that launch asks for a new instance
    /// and gets one. The first start then goes through and is handed to that new instance.
    private func newInstanceNextToAnOverdueLaunch() throws -> (Sim, LaunchRequest, LaunchRequest, ProcKey) {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let first = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        sim.world.now += 1
        sim.world.procs.append(Proc(key: ProcKey(pid: 8400, start: sim.world.now), bundleID: Sim.word, bundlePath: Sim.path(Sim.word),
                                    parentIsLaunchd: false, extraArgs: ["--user-data-dir=/tmp/x"], env: .unreadable))
        _ = step(sim, .procsChanged)
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        sim.world.now += 1
        let second = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        XCTAssertTrue(second.newInstance, "precondition: only somebody else's instance is running, so a new one is asked for")
        XCTAssertEqual(second.environment["TZ"], "America/Los_Angeles")
        sim.world.now += 0.5
        let own = ProcKey(pid: 8401, start: sim.world.now)
        sim.world.procs.append(Proc(key: own, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.2
        return (sim, first, second, own)
    }

    func testANewInstanceThatWasClaimedStaysClaimedWhenAnOverdueLaunchIsHandedToIt() throws {
        let (sim, first, second, own) = try newInstanceNextToAnOverdueLaunch()
        let said = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: own))), Sim.word)
        XCTAssertEqual(said, [.launched])
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        sim.world.now += 1
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: own)))
        _ = step(sim, .procsChanged)
        XCTAssertFalse(sim.state.contested.contains(own), "the instance the system made for the second launch is now \"not known\"")
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        XCTAssertEqual(sim.status(own), .active(.injected))
    }

    func testANewInstanceIsItsLaunchsOwnWorkAlsoWhenTheOverdueLaunchCompletesFirst() throws {
        let (sim, first, second, own) = try newInstanceNextToAnOverdueLaunch()
        let early = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: own))), Sim.word)
        XCTAssertEqual(early, [], "nobody waits for the overdue launch: its completion is recorded, not reported")
        sim.world.now += 0.1
        let said = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: own))), Sim.word)
        _ = step(sim, .procsChanged)
        XCTAssertEqual(said, [.launched], "the launch that asked for a new instance and got it")
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        XCTAssertEqual(sim.status(own), .active(.injected))
    }

    /// Two launches with different zones are with the system; the process shows the zone of the
    /// second. That is what it was started with: the first launch's claim does not stand against it.
    func testAProcessThatShowsItsZoneSettlesADispute() throws {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let first = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        sim.config.manualZone = "America/Los_Angeles"
        _ = step(sim, .configChanged)
        let second = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        XCTAssertFalse(second.newInstance)
        sim.world.now += 2
        let own = ProcKey(pid: 8410, start: sim.world.now)
        sim.world.procs.append(Proc(key: own, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .readable(tz: "America/Los_Angeles", hasTZFILE: false)))
        sim.world.now += 0.3
        let said = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: own))), Sim.word)
        XCTAssertEqual(said, [.launched])
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        // The first launch was handed to that instance.
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: own)))
        XCTAssertEqual(sim.state.ledger[own]?.tz, "America/Los_Angeles")
        XCTAssertFalse(sim.state.contested.contains(own))
        XCTAssertNil(first.environment["TZ"].flatMap { $0 == "America/Los_Angeles" ? $0 : nil }, "precondition: the first launch carried another zone")
    }

    // MARK: - Two names of one zone, at each place where two launches are compared (the review
    // found that three of them could go back to comparing names without a test failing).

    /// At a repeated reopen: the hand-over passed Europe/Kyiv, the repeat passes Europe/Kiev.
    func testAHandOverAndItsRepeatWithTwoNamesOfOneZoneAreNotADispute() throws {
        let sim = Sim(manualZone: "Europe/Kyiv")
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.holdLaunches = true
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        guard case .launching(_, let passed)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        XCTAssertEqual(passed, "Europe/Kyiv")
        sim.world.now += 120
        sim.clearActions()
        sim.crashAndRestart()
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        sim.config.manualZone = "Europe/Kiev"
        _ = step(sim, .configChanged)
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        XCTAssertEqual(repeated.environment["TZ"], "Europe/Kiev")
        sim.world.now += 0.5
        let only = ProcKey(pid: 8420, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        let said = reportKinds(step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: only))), Sim.word)
        XCTAssertEqual(said, [.launched], "whichever of the two made it, its zone is Kyiv")
        XCTAssertFalse(sim.state.contested.contains(only))
        XCTAssertEqual(sim.status(only), .active(.injected))
    }

    /// A launch that was given up, and a later one under the zone's other name.
    func testAGivenUpLaunchWithTheOtherNameOfTheZoneCastsNoDoubt() {
        let sim = Sim(manualZone: "Europe/Kyiv")
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.holdLaunches = true
        sim.send(userLaunch(Sim.word))
        sim.advance(sim.config.timing.intentExpiry + 30)
        XCTAssertEqual(sim.state.lapsedLaunches.count, 1, "precondition: the launch has been given up and is remembered")
        sim.holdLaunches = false
        sim.config.manualZone = "Europe/Kiev"
        sim.send(.configChanged)
        sim.advance(600)
        sim.clearActions()
        sim.send(userLaunch(Sim.word))
        sim.advance(10)
        XCTAssertEqual(kinds(sim, Sim.word), [.launched])
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        XCTAssertEqual(sim.state.lapsedLaunches.count, 1, "and the doubt is not spent on a process it does not dispute")
    }

    /// The completion of a launch that was given up arrives after all and names a process that
    /// a later launch claimed under the zone's other name.
    func testTheLateCompletionOfAGivenUpLaunchWithTheOtherNameUnclaimsNothing() throws {
        let sim = Sim(manualZone: "Europe/Kyiv")
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let first = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += sim.config.timing.launchTimeout + 5
        _ = step(sim, .tick)
        sim.world.now += sim.config.timing.intentExpiry
        _ = step(sim, .tick)
        XCTAssertEqual(sim.state.lapsedLaunches.count, 1, "precondition: given up and remembered")
        sim.config.manualZone = "Europe/Kiev"
        _ = step(sim, .configChanged)
        let second = try XCTUnwrap(launchRequests(step(sim, userLaunch(Sim.word))).first)
        sim.world.now += 1
        let only = ProcKey(pid: 8430, start: sim.world.now)
        sim.world.procs.append(Proc(key: only, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        sim.world.now += 0.3
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: second.opID, outcome: LaunchOutcome(key: only)))
        XCTAssertEqual(sim.state.ledger[only]?.tz, "Europe/Kiev")
        sim.world.now += 1
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: first.opID, outcome: LaunchOutcome(key: only)))
        XCTAssertEqual(sim.state.ledger[only]?.tz, "Europe/Kiev", "the entry is taken away on account of the zone's other name")
        XCTAssertFalse(sim.state.contested.contains(only))
    }

    // MARK: - A process that started long after a hand-over and just before its repeat (found by
    // the random driver with independent seeds: seed 2878008529, no deaths of the tool). A
    // reopen is answered "failed" and the user is asked. Minutes later the user starts Word
    // from the Dock and, before the process list shows it, answers "reopen it". The repeat lands
    // on that start. It was taken for the product of the launch that had failed minutes before
    // and entered in the ledger with that launch's zone.

    func testAStartLongAfterAHandOverIsNotTakenForItsProduct() throws {
        let sim = reopenInFlight(unreadable: true)
        guard case .launching(_, let passed)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        XCTAssertEqual(passed, "Asia/Tokyo")
        let held = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: held.opID, outcome: LaunchOutcome(key: nil, error: "cannot be opened")))
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)

        // Four minutes later: a start from the Dock, in the real zone, not listed yet.
        sim.world.now += 240
        let own = ProcKey(pid: 7900, start: sim.world.now)
        sim.world.now += 0.2
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        sim.world.now += 0.3
        sim.world.procs.append(Proc(key: own, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: own)))
            + step(sim, .procsChanged)

        XCTAssertNil(sim.state.ledger[own], "a start minutes after the hand-over is more likely the user's own")
        XCTAssertFalse(reportKinds(produced, Sim.word).contains(.launched))
        XCTAssertNotEqual(sim.status(own), .active(.injected), "\"in effect\" for a start from the Dock")
        XCTAssertTrue(produced.allSatisfy { if case .terminate = $0 { return false } else { return true } },
                      "and it is not quit on a guess either: it may be the hand-over's product after all")
        XCTAssertNil(sim.state.intents[Sim.word], "the app is running: nothing is owed")
    }

    /// Soon after the hand-over it is taken for the product, as at a start of the tool.
    func testAStartSoonAfterAHandOverIsTakenForItsProduct() throws {
        let sim = reopenInFlight(unreadable: true)
        let held = try XCTUnwrap(sim.state.pendingLaunches[Sim.word])
        _ = step(sim, .launchCompleted(bundleID: Sim.word, opID: held.opID, outcome: LaunchOutcome(key: nil, error: "cannot be opened")))
        XCTAssertEqual(phase(sim, Sim.word), .awaitingUser)
        // The launch goes through after all (measured once); the list does not show it yet.
        sim.world.now += 2
        let product = ProcKey(pid: 7910, start: sim.world.now)
        sim.world.now += 0.2
        let repeated = try XCTUnwrap(launchRequests(step(sim, .userResolveIntent(bundleID: Sim.word, reopen: true))).first)
        sim.world.now += 0.3
        sim.world.procs.append(Proc(key: product, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: product)))
        XCTAssertEqual(reportKinds(produced, Sim.word), [.launched])
        XCTAssertEqual(sim.state.ledger[product]?.tz, "Asia/Tokyo")
    }

    /// The completion can name a process that the process list does not show yet (seed
    /// 3606010659 with independent seeds: the tool died twice within a second of handing a
    /// reopen over). What it is cannot be judged at that moment. It is the product of the
    /// hand-over often enough: when it turns up it is not quit as a cold start by the user.
    func testAProcessNamedBeforeItIsListedIsNotRepairedWhenItTurnsUp() throws {
        let sim = reopenInFlight(unreadable: true, enforce: .auto)
        guard case .launching(let since, _)? = phase(sim, Sim.word) else { return XCTFail("precondition: the reopen is in flight") }
        // The tool dies right after the hand-over and is back half a second later: the reopen is repeated.
        sim.world.now = since + 0.5
        sim.state = try XCTUnwrap(EngineState(persisted: sim.state.persisted))
        sim.world.toolStart = sim.world.now
        let repeated = try XCTUnwrap(launchRequests(step(sim, .toolStarted(afterCrash: true))).first)
        // The system had gone through with the first launch; the repeat lands on its product,
        // which the list does not show when the completion arrives.
        let product = ProcKey(pid: 7950, start: since + 0.3)
        sim.world.now = since + 1.2
        var produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: repeated.opID, outcome: LaunchOutcome(key: product)))
        sim.world.now = since + 1.5
        sim.world.procs.append(Proc(key: product, bundleID: Sim.word, bundlePath: Sim.path(Sim.word), parentIsLaunchd: true,
                                    extraArgs: [], env: .unreadable))
        produced += step(sim, .procsChanged)
        sim.world.now += 5
        produced += step(sim, .tick)
        XCTAssertTrue(produced.allSatisfy { if case .terminate = $0 { return false } else { return true } },
                      "the app the tool has just reopened is quit again as a cold start outside the tool")
        XCTAssertNotEqual(sim.status(product), .active(.injected), "nothing is claimed about it either")
    }

    // MARK: - V9. A reopen that is due is held back while an instance is listed whose arguments
    // cannot be read, "which ends by itself within seconds". Whether that state occurs at all,
    // and whether it always ends, has not been measured; the hold had no bound. When it did not
    // end, the app stayed "being restarted" for good: requests for it were refused as busy, the
    // promise could not be cancelled, and the engine woke every second.

    func testV9_aReopenIsNotHeldForEverByAnInstanceThatCannotBeJudged() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word, startedAgo: 100)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(1)
        XCTAssertTrue(sim.instances(Sim.word).isEmpty, "precondition: Word has quit; the reopen is due in 2.5 s")
        // An instance of Word is listed whose arguments the kernel does not give, now or later.
        sim.world.procs.append(Proc(key: ProcKey(pid: 7600, start: sim.world.now), bundleID: Sim.word, bundlePath: Sim.path(Sim.word),
                                    parentIsLaunchd: true, extraArgs: nil, env: .unreadable))
        sim.clearActions()
        sim.advance(3600)

        let wakes = sim.actions.filter { if case .wake = $0 { return true } else { return false } }.count
        XCTAssertNil(sim.state.intents[Sim.word], "an hour later the promise is still waiting: \(String(describing: sim.state.intents[Sim.word]?.phase))")
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state), "and every request for Word is refused as busy")
        XCTAssertLessThan(wakes, 400, "the engine has been woken \(wakes) times in that hour")
    }
}
