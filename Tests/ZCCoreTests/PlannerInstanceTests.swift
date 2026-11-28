import XCTest
@testable import ZCCore

/// Scenario tests about instance identity: several instances of one app, instances that somebody
/// else started, apps that restart themselves, and which launches the tool may call its own.
///
/// Every expectation comes from the approved plan (sections 4, 9, 12, 13 and 14), not from what the
/// planner happens to do. The plan sentence is given, translated, above each test. A failing test
/// here means that the planner and the plan disagree.
final class PlannerInstanceTests: XCTestCase {

    /// The flag the plan names for Chromium-family restarts (section 9, launch).
    private let restoreFlag = "--restore-last-session"

    // MARK: - Helpers

    /// "Start with this zone" from the menu, or `zonecloak open`.
    private func launch(_ sim: Sim, _ b: BundleID, urls: [String] = [], args: [String] = []) {
        sim.send(.userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: urls, args: args))
    }

    /// A second instance the way a test driver starts it: the driver's own child process, with its own profile directory.
    @discardableResult
    private func driverChild(_ sim: Sim, _ b: BundleID, profile: String = "/tmp/driver-profile") -> ProcKey {
        sim.coldStart(b, parentIsLaunchd: false, extraArgs: ["--user-data-dir=\(profile)"])
    }

    /// Changes the zone that "follow" rules use while exit sync is off.
    private func changeZone(_ sim: Sim, to zone: ZoneID) {
        sim.config.manualZone = zone
        sim.send(.configChanged)
    }

    /// Adds an instance with full control over its identity and over what can be read about it.
    /// The caller sends `.procsChanged` when the planner is meant to notice.
    @discardableResult
    private func addInstance(_ sim: Sim, _ b: BundleID, pid: Int32, start: Timestamp, env: EnvRead,
                             parentIsLaunchd: Bool? = true, extraArgs: [String]? = []) -> ProcKey {
        let key = ProcKey(pid: pid, start: start)
        sim.world.procs.append(Proc(key: key, bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: parentIsLaunchd,
                                    extraArgs: extraArgs, env: env))
        return key
    }

    /// One planner step whose actions the simulator does NOT carry out. The test then plays the
    /// platform itself: it decides which process an open lands on and when the callback arrives.
    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequests(in actions: [Action]) -> [LaunchRequest] {
        actions.compactMap { if case .launch(let r) = $0 { return r } else { return nil } }
    }

    private func terminations(in actions: [Action]) -> [ProcKey] {
        actions.compactMap { if case .terminate(let k) = $0 { return k } else { return nil } }
    }

    /// Plays the platform by hand from the moment `victim` exits until the reopen is due,
    /// and returns the launch the planner issues then (without carrying it out).
    private func reopenByHand(_ sim: Sim, after victim: ProcKey) -> LaunchRequest? {
        sim.exit(victim, notify: false)
        sim.world.now += 0.5
        var produced = step(sim, .procsChanged)
        sim.world.now += sim.config.timing.reopenDelay
        produced += step(sim, .tick)
        return launchRequests(in: produced).first
    }

    private func isActive(_ status: AppStatus) -> Bool {
        if case .active = status { return true }
        return false
    }

    // MARK: - 1. External instances

    // Plan section 9, observe: a process that is not in the ledger and is not an ordinary start (its
    // parent is not launchd, or argv carries arguments the tool would not add) is EXTERNAL when the
    // app has another instance: "label only, never handled".
    // Plan section 12: with several instances the row shows the main instance and notes "external instance".
    func testDriverChildWithOwnProfileIsExternalAndLeftAlone() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.chrome)
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.advance(30)
        sim.clearActions()

        let driven = driverChild(sim, Sim.chrome)
        sim.advance(120)

        XCTAssertEqual(sim.status(driven), .external)
        XCTAssertEqual(sim.status(main), .active(.injected))
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertNil(sim.state.ledger[driven])
        let row = sim.row(Sim.chrome)
        XCTAssertEqual(row.status, .active(.injected))
        XCTAssertEqual(row.externalInstances, 1)
        XCTAssertEqual(row.pendingInstances, 0)
    }

    /// The tool-launched main instance runs next to `externals` driver instances; the zone changes;
    /// the user restarts the app.
    private func restartMainNextToExternals(_ externals: Int) throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.chrome)
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        let driven = (0..<externals).map { driverChild(sim, Sim.chrome, profile: "/tmp/driver-profile-\($0)") }

        changeZone(sim, to: "America/Los_Angeles")
        sim.advance(120)
        // A zone change never restarts anything by itself.
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(main), .needsRelaunch)
        for key in driven { XCTAssertEqual(sim.status(key), .external) }
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.chrome).externalInstances, externals)

        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        XCTAssertEqual(sim.terminated, [main], "only the main instance is asked to quit")
        sim.advance(30)

        XCTAssertEqual(sim.terminated, [main], "an external instance must never be asked to quit")
        for key in driven { XCTAssertNotNil(sim.status(key), "an external instance must still be running") }
        XCTAssertEqual(sim.launches.count, 1,
                       "the tool quit the main instance, so it must reopen it once, next to the external instance(s)")
        guard let reopen = sim.launches.first, sim.launches.count == 1 else { return }
        XCTAssertTrue(reopen.newInstance, "without a new-instance request the open lands on an external instance")
        XCTAssertEqual(reopen.environment, ["TZ": "America/Los_Angeles", "__XPC_TZ": "America/Los_Angeles"])

        XCTAssertEqual(sim.instances(Sim.chrome).count, externals + 1)
        let reopened = try XCTUnwrap(sim.instances(Sim.chrome).first { !driven.contains($0.key) }?.key)
        XCTAssertNotEqual(reopened, main)
        XCTAssertEqual(Array(sim.state.ledger.keys), [reopened], "only the instance the tool started is in the ledger")
        XCTAssertEqual(sim.status(reopened), .active(.injected))
        for key in driven { XCTAssertEqual(sim.status(key), .external) }
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertEqual(sim.row(Sim.chrome).externalInstances, externals)
    }

    // Plan section 9, relaunch: victims are the non-EXTERNAL instances whose zone is wrong; "instances
    // in the right zone and external instances are never touched"; "an app this tool quit is always
    // reopened". Plan section 9, launch: "when only EXTERNAL instances of the app are left, ask for a
    // new instance (createsNewApplicationInstance)".
    // Plan section 13, S6: start a second instance with --user-data-dir next to the main one and
    // restart the main one while it exists; the two must not affect each other.
    func testRestartingMainNextToOneExternalReopensAsNewInstance() throws {
        try restartMainNextToExternals(1)
    }

    // Same sentences as above, with two driver instances instead of one.
    func testRestartingMainNextToTwoExternalsReopensAsNewInstance() throws {
        try restartMainNextToExternals(2)
    }

    // Plan section 9, launch (shared by relaunch, keep-warm, the menu's "start with this zone" and
    // `zonecloak open`): "when only EXTERNAL instances of the app are left, ask for a new instance".
    // Without that request LaunchServices hands the open, and its URL, to an external instance.
    func testStartNextToOnlyExternalInstancesAsksForANewInstance() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        // A test driver runs two Chromes of its own; the user's Chrome is not running.
        let first = driverChild(sim, Sim.chrome, profile: "/tmp/driver-a")
        let second = driverChild(sim, Sim.chrome, profile: "/tmp/driver-b")
        XCTAssertEqual(sim.status(first), .external)
        XCTAssertEqual(sim.status(second), .external)
        sim.advance(30)

        launch(sim, Sim.chrome, urls: ["https://example.com/"])
        sim.advance(30)

        XCTAssertTrue(sim.terminated.isEmpty, "external instances are never touched")
        XCTAssertEqual(sim.launches.count, 1)
        let request = try XCTUnwrap(sim.launches.first)
        XCTAssertEqual(request.urls, ["https://example.com/"])
        XCTAssertTrue(request.newInstance, "only external instances are running: the open must ask for a new instance")
        guard request.newInstance else { return }
        XCTAssertEqual(sim.instances(Sim.chrome).count, 3)
        let own = try XCTUnwrap(sim.instances(Sim.chrome).first { $0.key != first && $0.key != second }?.key)
        XCTAssertEqual(Array(sim.state.ledger.keys), [own])
        XCTAssertEqual(sim.status(own), .active(.injected))
        XCTAssertEqual(sim.status(first), .external)
        XCTAssertEqual(sim.status(second), .external)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertEqual(sim.row(Sim.chrome).externalInstances, 2)
    }

    // Plan section 9, observe: not in the ledger and not an ordinary start -> "the app has another
    // instance ? EXTERNAL : NEEDS_RELAUNCH". The label therefore lasts only while another instance
    // exists. Such an instance is never repaired automatically: repair is for ordinary cold starts.
    func testExternalLabelLastsOnlyWhileAnotherInstanceExists() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.chrome)
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        let driven = driverChild(sim, Sim.chrome)
        XCTAssertEqual(sim.status(driven), .external)
        sim.advance(5)
        sim.clearActions()

        // The user quits the main instance; the tool has no part in it.
        sim.exit(main)
        sim.advance(120)

        XCTAssertEqual(sim.status(driven), .needsRelaunch)
        let row = sim.row(Sim.chrome)
        XCTAssertEqual(row.status, .needsRelaunch)
        XCTAssertEqual(row.externalInstances, 0)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // MARK: - 2. Ordinary second instances and starts that are not ordinary

    // Plan section 9, observe: automatic repair needs "p is the app's only instance"; "everything
    // else -> NEEDS_RELAUNCH". Plan section 9, relaunch: victims are only the instances whose zone is
    // wrong, and "another non-EXTERNAL instance is still running -> clear the intent, do not launch".
    // Plan section 12: the row shows the main instance and "N more instances pending".
    func testSecondOrdinaryInstanceIsOnlyFlaggedAndManualRestartQuitsOnlyIt() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.chrome)
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.advance(30)
        sim.clearActions()

        // `open -n`: a second instance through LaunchServices. Parent launchd, plain argv, no TZ.
        let second = sim.coldStart(Sim.chrome)
        sim.advance(8)
        XCTAssertTrue(sim.terminated.isEmpty, "not the only instance: no automatic repair")
        XCTAssertEqual(sim.status(second), .needsRelaunch)
        XCTAssertEqual(sim.status(main), .active(.injected))
        var row = sim.row(Sim.chrome)
        XCTAssertEqual(row.status, .active(.injected))
        XCTAssertEqual(row.pendingInstances, 1)
        XCTAssertEqual(row.externalInstances, 0)
        sim.advance(120)
        XCTAssertTrue(sim.terminated.isEmpty)

        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(30)

        XCTAssertEqual(sim.terminated, [second], "the instance in the right zone is never touched")
        XCTAssertTrue(sim.launches.isEmpty, "a correct instance is still running: nothing to launch")
        XCTAssertEqual(sim.instances(Sim.chrome).map(\.key), [main])
        XCTAssertTrue(sim.state.intents.isEmpty)
        row = sim.row(Sim.chrome)
        XCTAssertEqual(row.status, .active(.injected))
        XCTAssertEqual(row.pendingInstances, 0)
    }

    // Plan section 9, observe: not in the ledger and not an ordinary start ("the parent is not
    // launchd, or argv carries arguments the tool would not add; what cannot be read counts as not
    // ordinary") -> EXTERNAL only if the app has another instance, otherwise NEEDS_RELAUNCH.
    // Plan section 16, item 4: automatic repair is done only for an ordinary start.
    func testSoleInstanceThatIsNotAnOrdinaryStartIsFlaggedButNeverRepaired() {
        struct Variant {
            let name: String
            let parentIsLaunchd: Bool?
            let extraArgs: [String]?
        }
        let variants = [
            Variant(name: "child of another process", parentIsLaunchd: false, extraArgs: []),
            Variant(name: "argv the tool would not add", parentIsLaunchd: true,
                    extraArgs: ["--user-data-dir=/tmp/other-profile"]),
            Variant(name: "a tool argument next to a foreign one", parentIsLaunchd: true,
                    extraArgs: ["--restore-last-session", "--incognito"]),
            Variant(name: "parent unknown", parentIsLaunchd: nil, extraArgs: []),
            Variant(name: "argv unreadable", parentIsLaunchd: true, extraArgs: nil),
        ]
        for variant in variants {
            let sim = Sim()
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.start()
            let key = addInstance(sim, Sim.chrome, pid: 4100, start: sim.world.now,
                                  env: .readable(tz: nil, hasTZFILE: false),
                                  parentIsLaunchd: variant.parentIsLaunchd, extraArgs: variant.extraArgs)
            sim.send(.procsChanged)
            sim.advance(120)

            XCTAssertTrue(sim.terminated.isEmpty, variant.name)
            XCTAssertTrue(sim.launches.isEmpty, variant.name)
            XCTAssertEqual(sim.status(key), .needsRelaunch, variant.name)
            let row = sim.row(Sim.chrome)
            XCTAssertEqual(row.status, .needsRelaunch, variant.name)
            XCTAssertEqual(row.externalInstances, 0, variant.name)
        }

        // Control: the very same process as an ordinary start is repaired, so the variants above
        // are held back by how they were started and by nothing else.
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let ordinary = addInstance(sim, Sim.chrome, pid: 4100, start: sim.world.now,
                                   env: .readable(tz: nil, hasTZFILE: false))
        sim.send(.procsChanged)
        XCTAssertEqual(sim.terminated, [ordinary])
    }

    // Plan section 9, observe: automatic repair requires "trigger == a new process appeared ... and p
    // is the app's only instance"; "everything else -> NEEDS_RELAUNCH".
    // Plan section 16, item 4: automatic repair is done only for the only instance.
    func testColdStartThatIsNotTheOnlyInstanceIsNeverRepaired() {
        // (a) Two ordinary cold starts reported together.
        do {
            let sim = Sim()
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.start()
            let first = sim.coldStart(Sim.chrome, notify: false)
            let second = sim.coldStart(Sim.chrome)
            sim.advance(2)
            XCTAssertTrue(sim.terminated.isEmpty)
            XCTAssertEqual(sim.status(first), .needsRelaunch)
            XCTAssertEqual(sim.status(second), .needsRelaunch)
            var row = sim.row(Sim.chrome)
            XCTAssertEqual(row.status, .needsRelaunch)
            XCTAssertEqual(row.pendingInstances, 1)

            // One of them goes away while the other is still younger than 10 s. An exit is not
            // "a new process appeared", so the survivor stays flagged.
            sim.exit(first)
            sim.advance(120)
            XCTAssertTrue(sim.terminated.isEmpty)
            XCTAssertTrue(sim.launches.isEmpty)
            row = sim.row(Sim.chrome)
            XCTAssertEqual(row.status, .needsRelaunch)
            XCTAssertEqual(row.pendingInstances, 0)
        }
        // (b) An ordinary cold start next to a driver's instance.
        do {
            let sim = Sim()
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.start()
            let driven = driverChild(sim, Sim.chrome)
            XCTAssertEqual(sim.status(driven), .needsRelaunch, "the only instance is not external")
            sim.advance(60)

            let docked = sim.coldStart(Sim.chrome)
            sim.advance(120)
            XCTAssertTrue(sim.terminated.isEmpty)
            XCTAssertTrue(sim.launches.isEmpty)
            XCTAssertEqual(sim.status(driven), .external)
            XCTAssertEqual(sim.status(docked), .needsRelaunch)
            let row = sim.row(Sim.chrome)
            XCTAssertEqual(row.status, .needsRelaunch)
            XCTAssertEqual(row.externalInstances, 1)
            XCTAssertEqual(row.pendingInstances, 0)
        }
    }

    // Plan section 9, relaunch: "terminate() each victim ... all victims have exited -> wait 3 s ...
    // launch(b, want(b))"; "not exited after 20 s -> WAITING_QUIT: no further events are sent; once
    // you quit it yourself the relaunch continues from 'all victims have exited'".
    func testReopenWaitsUntilEveryVictimIsGoneAndHappensOnce() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.chrome]
        sim.start()
        let first = sim.coldStart(Sim.chrome)
        let second = sim.coldStart(Sim.chrome)
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        XCTAssertEqual(sim.terminated.count, 2)
        XCTAssertEqual(Set(sim.terminated), [first, second])

        // One instance goes away; the other one sits on an unsaved-changes dialog.
        sim.advance(1)
        sim.exit(first)
        sim.advance(60)
        XCTAssertTrue(sim.launches.isEmpty, "one victim is still running")
        XCTAssertEqual(sim.row(Sim.chrome).status, .waitingQuit)
        // The instance that stayed was asked twice more within the quit timeout; the one that
        // left was asked once. WAITING_QUIT itself sends no further events.
        XCTAssertEqual(sim.terminated.filter { $0 == first }.count, 1)
        XCTAssertEqual(sim.terminated.filter { $0 == second }.count, 3)

        sim.exit(second)
        sim.advance(30)
        XCTAssertEqual(sim.launches.count, 1, "one reopen for the whole relaunch")
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertEqual(sim.terminated.count, 4, "nothing was sent while waiting or afterwards")
    }

    // MARK: - 3. Apps that restart themselves

    // Plan section 12: "Firefox restarts itself with its original environment; when the environment
    // can be read it is judged ACTIVE". Plan section 9, actual(): a readable environment decides.
    // Plan section 12, evidence: "injected = the environment read-back or the ledger shows that the
    // process was born with the target zone".
    func testFirefoxSelfRestartWithReadableEnvironmentStaysActive() throws {
        for parentIsLaunchd in [true, false] {
            let sim = Sim()
            sim.rule(Sim.firefox, .follow, enforce: .auto)
            sim.start()
            launch(sim, Sim.firefox)
            let first = try XCTUnwrap(sim.instances(Sim.firefox).first?.key)
            sim.advance(300)
            sim.clearActions()

            // Firefox applies an update and restarts itself: a new process that inherited TZ and
            // that the tool did not start.
            sim.exit(first, notify: false)
            let second = sim.coldStart(Sim.firefox, tz: "Asia/Tokyo", parentIsLaunchd: parentIsLaunchd)
            sim.advance(120)

            XCTAssertTrue(sim.state.ledger.isEmpty, "the new process is not one the tool started")
            XCTAssertTrue(sim.terminated.isEmpty)
            XCTAssertTrue(sim.launches.isEmpty)
            XCTAssertEqual(sim.status(second), .active(.injected))
            XCTAssertEqual(sim.row(Sim.firefox).status, .active(.injected))
        }
    }

    // Plan section 12: Firefox restarts itself with its original environment; "when it cannot be read
    // the app is shown as NEEDS_RELAUNCH and is not handled automatically".
    // Plan section 9: "Firefox-family apps are prompt-only on systems where the environment cannot be
    // read: a self-restart that kept the environment cannot be told from a cold start there".
    func testFirefoxSelfRestartWithUnreadableEnvironmentIsOnlyFlagged() throws {
        for parentIsLaunchd in [true, false] {
            let sim = Sim()
            sim.envUnreadable = [Sim.firefox]
            sim.rule(Sim.firefox, .follow, enforce: .auto)
            sim.start()
            launch(sim, Sim.firefox)
            let first = try XCTUnwrap(sim.instances(Sim.firefox).first?.key)
            // The ledger is the evidence while the environment cannot be read.
            XCTAssertEqual(sim.status(first), .active(.injected))
            sim.advance(300)
            sim.clearActions()

            sim.exit(first, notify: false)
            let second = sim.coldStart(Sim.firefox, tz: "Asia/Tokyo", parentIsLaunchd: parentIsLaunchd)
            sim.advance(120)

            XCTAssertTrue(sim.terminated.isEmpty, "never repaired automatically, even with enforce = auto")
            XCTAssertTrue(sim.launches.isEmpty)
            XCTAssertTrue(sim.state.ledger.isEmpty)
            XCTAssertEqual(sim.status(second), .needsRelaunch)
            XCTAssertEqual(sim.row(Sim.firefox).status, .needsRelaunch)
        }
    }

    // Plan section 9, observe: a start is not ordinary when "argv carries arguments the tool would not
    // add". --restore-last-session is an argument the tool adds itself (section 9, launch), so a
    // Chromium that started itself again under launchd, with only that flag and without TZ, is an
    // ordinary cold start: new, not in the ledger, auto, younger than 10 s, the only instance
    // -> relaunch(automatic). Plan section 12: Chromium's self-restart "does not carry the environment".
    func testChromiumSelfRelaunchCountsAsOrdinaryStartAndIsRepaired() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.chrome)
        let first = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.advance(300)
        sim.clearActions()

        sim.exit(first, notify: false)
        let selfStarted = sim.coldStart(Sim.chrome, parentIsLaunchd: true, extraArgs: [restoreFlag])
        XCTAssertEqual(sim.terminated, [selfStarted], "an ordinary cold start outside the tool is repaired")
        sim.advance(30)

        XCTAssertEqual(sim.terminated, [selfStarted])
        XCTAssertEqual(sim.launches.count, 1)
        let reopen = try XCTUnwrap(sim.launches.first)
        XCTAssertEqual(reopen.environment, ["TZ": "Asia/Tokyo", "__XPC_TZ": "Asia/Tokyo"])
        XCTAssertEqual(reopen.arguments.filter { $0 == restoreFlag }.count, 1)
        XCTAssertFalse(reopen.newInstance, "no instance is left, so there is no reason to ask for a new one")
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
        let current = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        XCTAssertEqual(Array(sim.state.ledger.keys), [current])
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))

        // With enforce = ask the same process is only flagged.
        let asking = Sim()
        asking.rule(Sim.chrome, .follow, enforce: .ask)
        asking.start()
        let flagged = asking.coldStart(Sim.chrome, parentIsLaunchd: true, extraArgs: [restoreFlag])
        asking.advance(120)
        XCTAssertTrue(asking.terminated.isEmpty)
        XCTAssertEqual(asking.status(flagged), .needsRelaunch)
    }

    // MARK: - 4. Which launches the tool may call its own

    // Plan section 9, launch: "pre = the app's pids before the open; t_open = now ... the process the
    // callback returns is recorded in the ledger when its pid is not in pre AND its start time is
    // >= t_open; otherwise (the open landed on an instance that already existed) nothing is recorded
    // and that process is observed once more". Plan section 4: in the ledger = started by this tool.
    func testOpenThatLandsOnAnInstanceStartedBeforeItIsNotAdopted() throws {
        for unreadable in [false, true] {
            let sim = Sim()
            if unreadable { sim.envUnreadable = [Sim.word] }
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.start()
            let old = sim.coldStart(Sim.word)
            sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
            XCTAssertEqual(sim.terminated, [old])

            let request = try XCTUnwrap(reopenByHand(sim, after: old))
            // During the quit phase somebody else started Word (a document was double-clicked). The
            // process list the planner worked from did not show it yet, so the open went out, and
            // LaunchServices handed it to that instance.
            let foreign = addInstance(sim, Sim.word, pid: 4242, start: sim.world.now - 1,
                                      env: unreadable ? .unreadable : .readable(tz: nil, hasTZFILE: false))
            sim.world.now += 0.2
            var produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: request.opID,
                                                      outcome: LaunchOutcome(key: foreign)))
            XCTAssertFalse(isActive(sim.row(Sim.word).status))
            sim.world.now += 0.1
            produced += step(sim, .procsChanged)
            sim.world.now += 60
            produced += step(sim, .tick)

            XCTAssertTrue(sim.state.ledger.isEmpty, "the callback named a process that existed before the open")
            XCTAssertTrue(launchRequests(in: produced).isEmpty, "no second open on top of it")
            XCTAssertTrue(terminations(in: produced).isEmpty, "enforce = ask: only flagged")
            XCTAssertEqual(sim.status(foreign), .needsRelaunch)
            XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        }
    }

    // Plan section 9, launch: when the open landed on an existing instance, "nothing is recorded and
    // that process is observed once more"; observe: "while the tool is quitting or starting the app
    // -> skip; when the operation is over, evaluate once with the original trigger". For the foreign
    // instance the original trigger is "a new process appeared", so with enforce = auto it is what
    // any cold start outside the tool is: repaired.
    func testForeignInstanceThatAbsorbedTheOpenIsHandledAsAColdStart() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.start()
        let old = sim.coldStart(Sim.word)
        XCTAssertEqual(sim.terminated, [old], "the first cold start is repaired automatically")

        let request = try XCTUnwrap(reopenByHand(sim, after: old))
        let foreign = addInstance(sim, Sim.word, pid: 4242, start: sim.world.now - 1, env: .unreadable)
        sim.world.now += 0.2
        let produced = step(sim, .launchCompleted(bundleID: Sim.word, opID: request.opID,
                                                  outcome: LaunchOutcome(key: foreign)))

        XCTAssertTrue(sim.state.ledger.isEmpty)
        XCTAssertFalse(isActive(sim.row(Sim.word).status))
        XCTAssertEqual(terminations(in: produced), [foreign])
        XCTAssertEqual(sim.state.intents[Sim.word]?.source, .auto)
        XCTAssertEqual(sim.state.intents[Sim.word]?.victims, [foreign])
    }

    // Plan section 9, launch: "the process the callback returns is recorded when its pid is not in
    // pre ...; otherwise nothing is recorded". The new-instance request is marked "to be verified by
    // S6": if LaunchServices does not honour it, the open lands on an external instance, which must
    // then neither enter the ledger nor be touched (section 9, relaunch: "external instances are
    // never touched").
    func testOpenAbsorbedByAnExternalInstanceDoesNotAdoptIt() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        launch(sim, Sim.chrome)
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        let first = driverChild(sim, Sim.chrome, profile: "/tmp/driver-a")
        let second = driverChild(sim, Sim.chrome, profile: "/tmp/driver-b")
        changeZone(sim, to: "America/Los_Angeles")
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        XCTAssertEqual(sim.terminated, [main])

        let request = try XCTUnwrap(reopenByHand(sim, after: main))
        XCTAssertTrue(request.newInstance)
        sim.world.now += 0.2
        var produced = step(sim, .launchCompleted(bundleID: Sim.chrome, opID: request.opID,
                                                  outcome: LaunchOutcome(key: first)))
        sim.world.now += 60
        produced += step(sim, .tick)

        XCTAssertTrue(sim.state.ledger.isEmpty, "the callback named a process that was there before the open")
        XCTAssertTrue(terminations(in: produced).isEmpty)
        XCTAssertEqual(sim.status(first), .external)
        XCTAssertEqual(sim.status(second), .external)
        XCTAssertFalse(isActive(sim.row(Sim.chrome).status), "no instance of the tool's own is running")
    }

    // Plan section 9, launch: "otherwise (the open landed on an instance that already existed) ->
    // nothing is recorded"; a new instance is requested only "when only EXTERNAL instances are left".
    // Plan section 9, `zonecloak open`: the address is withheld only while the app runs in the wrong zone.
    // Delivering a URL to a running instance in the right zone must neither rewrite that instance's
    // ledger entry nor turn a foreign instance into one of the tool's own.
    func testOpenLandingOnARunningInstanceRecordsNothing() throws {
        // (a) The tool's own instance.
        do {
            let sim = Sim()
            sim.rule(Sim.chrome, .follow, enforce: .ask)
            sim.start()
            launch(sim, Sim.chrome, args: ["--profile-directory=Work"])
            let own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
            let entry = try XCTUnwrap(sim.state.ledger[own])
            sim.advance(30)
            sim.clearActions()

            launch(sim, Sim.chrome, urls: ["https://example.com/"], args: ["--incognito"])
            sim.advance(30)

            XCTAssertEqual(sim.launches.count, 1)
            XCTAssertEqual(sim.launches.first?.urls, ["https://example.com/"])
            XCTAssertEqual(sim.launches.first?.newInstance, false)
            XCTAssertEqual(sim.instances(Sim.chrome).map(\.key), [own])
            XCTAssertEqual(sim.state.ledger, [own: entry])
            XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        }
        // (b) An instance somebody else started with the right TZ, for example from a shell that has it.
        do {
            let sim = Sim()
            sim.rule(Sim.firefox, .follow, enforce: .ask)
            sim.start()
            let foreign = sim.coldStart(Sim.firefox, tz: "Asia/Tokyo", parentIsLaunchd: false)
            XCTAssertEqual(sim.status(foreign), .active(.injected))

            launch(sim, Sim.firefox, urls: ["https://example.com/"])
            sim.advance(30)

            XCTAssertEqual(sim.launches.count, 1)
            XCTAssertEqual(sim.launches.first?.newInstance, false)
            XCTAssertTrue(sim.state.ledger.isEmpty)
            XCTAssertEqual(sim.instances(Sim.firefox).map(\.key), [foreign])
            XCTAssertEqual(sim.status(foreign), .active(.injected))
        }
    }

    // Plan section 9, observe: "while the tool itself is quitting or starting that app -> skip; when
    // the operation is over, evaluate once with the original trigger". Plan section 9, launch: the
    // process of the callback is recorded when its pid was not there before and it started at or
    // after the open. So the instance the tool starts ends up ledgered and ACTIVE no matter which of
    // "processes changed" and "launch completed" arrives first.
    func testOrderOfProcessNotificationAndLaunchCallbackDoesNotMatter() {
        enum Flow: String, CaseIterable {
            case firstStart, repairOfAColdStart, restartNextToTwoExternals
        }
        func run(_ flow: Flow, _ sim: Sim) {
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.start()
            switch flow {
            case .firstStart:
                launch(sim, Sim.chrome)
            case .repairOfAColdStart:
                sim.coldStart(Sim.chrome)
            case .restartNextToTwoExternals:
                launch(sim, Sim.chrome)
                driverChild(sim, Sim.chrome, profile: "/tmp/driver-a")
                driverChild(sim, Sim.chrome, profile: "/tmp/driver-b")
                changeZone(sim, to: "America/Los_Angeles")
                sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
            }
            sim.advance(120)
        }
        let expected: [Flow: (terminated: Int, launches: Int, instances: Int)] = [
            .firstStart: (0, 1, 1),
            .repairOfAColdStart: (1, 1, 1),
            .restartNextToTwoExternals: (1, 2, 3),
        ]

        for unreadable in [false, true] {
            for flow in Flow.allCases {
                let name = "\(flow.rawValue), environment \(unreadable ? "unreadable" : "readable")"
                let sims = [true, false].map { completionFirst -> Sim in
                    let sim = Sim()
                    sim.completionFirst = completionFirst
                    if unreadable { sim.envUnreadable = [Sim.chrome] }
                    run(flow, sim)
                    return sim
                }
                let callbackFirst = sims[0], notificationFirst = sims[1]

                XCTAssertEqual(callbackFirst.state, notificationFirst.state, name)
                XCTAssertEqual(callbackFirst.world, notificationFirst.world, name)
                XCTAssertEqual(callbackFirst.row(Sim.chrome), notificationFirst.row(Sim.chrome), name)
                XCTAssertEqual(callbackFirst.terminated, notificationFirst.terminated, name)
                XCTAssertEqual(callbackFirst.launches, notificationFirst.launches, name)

                for sim in sims {
                    let order = "\(name), \(sim.completionFirst ? "callback first" : "notification first")"
                    XCTAssertEqual(sim.terminated.count, expected[flow]?.terminated, order)
                    XCTAssertEqual(sim.launches.count, expected[flow]?.launches, order)
                    XCTAssertEqual(sim.instances(Sim.chrome).count, expected[flow]?.instances, order)
                    XCTAssertEqual(sim.state.ledger.count, 1, order)
                    XCTAssertTrue(sim.state.intents.isEmpty, order)
                    XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected), order)
                }
            }
        }
    }

    // Plan section 9, observe: "while the tool itself is ... starting that app -> skip". Until the
    // callback arrives, the process the tool has just started is not in the ledger; with an
    // unreadable environment it looks exactly like a cold start (new, young, the only instance).
    // It must not be "repaired", however late the callback is and whatever fires in between.
    func testOwnLaunchSeenBeforeItsCallbackIsNotRepaired() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let issued = step(sim, .userLaunch(bundleID: Sim.chrome, bundlePath: Sim.path(Sim.chrome), urls: [], args: []))
        let request = try XCTUnwrap(launchRequests(in: issued).first)

        // LaunchServices has created the process; the completion handler has not run yet.
        let born = addInstance(sim, Sim.chrome, pid: 7001, start: sim.world.now, env: .unreadable)
        var produced = step(sim, .procsChanged)
        sim.world.now += 4
        produced += step(sim, .tick)
        sim.world.now += 1
        produced += step(sim, .configChanged)
        XCTAssertTrue(terminations(in: produced).isEmpty)
        XCTAssertTrue(sim.state.intents.isEmpty)

        sim.world.now += 1
        produced = step(sim, .launchCompleted(bundleID: Sim.chrome, opID: request.opID, outcome: LaunchOutcome(key: born)))
        sim.world.now += 60
        produced += step(sim, .tick)
        XCTAssertTrue(terminations(in: produced).isEmpty)
        XCTAssertEqual(sim.state.ledger[born]?.tz, "Asia/Tokyo")
        XCTAssertEqual(sim.status(born), .active(.injected))
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    // MARK: - 5. Launches that fail

    // Plan section 9, launch: only "the process the callback returns" can enter the ledger. A launch
    // that fails returns no process: nothing is recorded, the app is simply not running, and the
    // planner starts nothing by itself afterwards.
    func testFailedFirstStartLeavesNothingBehind() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        sim.nextLaunchError = "the application could not be opened"
        launch(sim, Sim.chrome)
        sim.advance(900)

        XCTAssertEqual(sim.launches.count, 1, "the planner must not repeat a failed launch on its own")
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.state.ledger.isEmpty)
        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertTrue(sim.instances(Sim.chrome).isEmpty)
        XCTAssertEqual(sim.row(Sim.chrome).status, .notRunning)

        // No half-finished operation is left behind: the next start works normally.
        launch(sim, Sim.chrome)
        XCTAssertEqual(sim.launches.count, 2)
        XCTAssertEqual(sim.state.ledger.count, 1)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
    }

    // Same sentence, for the reopen that ends a relaunch. Plan section 9, guard: the tool must not
    // get into a loop of restarts; a reopen that failed is not a reason to quit or launch anything again.
    func testFailedReopenIsNotRetriedInALoop() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.start()
        let cold = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [cold])
        sim.nextLaunchError = "the application could not be opened"
        sim.advance(900)

        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.terminated, [cold])
        XCTAssertTrue(sim.state.ledger.isEmpty)
        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertTrue(sim.instances(Sim.chrome).isEmpty)
        XCTAssertEqual(sim.row(Sim.chrome).status, .notRunning)
        XCTAssertFalse(sim.state.guardState.paused.contains(Sim.chrome))
    }

    // MARK: - 6. The app comes back by other means while the tool waits

    // Plan section 9, relaunch: after 20 s the relaunch becomes WAITING_QUIT; "once you quit the app
    // yourself it continues from 'all victims have exited'": wait 3 s, then "another non-EXTERNAL
    // instance is still running -> clear the intent, do not launch".
    // Plan section 14, walk-through: "the app is reopened by somebody else while the tool waits for it to quit".
    func testAppReopenedByTheUserWhileTheToolWaitsForItToQuit() {
        for unreadable in [false, true] {
            let sim = Sim()
            if unreadable { sim.envUnreadable = [Sim.word] }
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.refusesQuit = [Sim.word]
            sim.start()
            let old = sim.coldStart(Sim.word)
            sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
            sim.advance(25)
            XCTAssertEqual(sim.row(Sim.word).status, .waitingQuit)

            // The user quits Word and at once double-clicks a document: a cold start without TZ,
            // before the tool has reopened anything.
            sim.exit(old, notify: false)
            let startedByUser = sim.coldStart(Sim.word)
            XCTAssertFalse(isActive(sim.row(Sim.word).status))
            sim.advance(1)
            XCTAssertFalse(isActive(sim.row(Sim.word).status))
            sim.advance(120)

            XCTAssertTrue(sim.launches.isEmpty, "the tool must not open on top of the instance the user started")
            XCTAssertEqual(Set(sim.terminated), [old], "only the instance the restart was about was ever asked to quit")
            XCTAssertTrue(sim.state.ledger.isEmpty)
            XCTAssertTrue(sim.state.intents.isEmpty)
            XCTAssertEqual(sim.status(startedByUser), .needsRelaunch)
            XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
        }
    }

    // Plan section 4: a process is identified by (pid, start time). Plan section 9, relaunch: "once you
    // quit it yourself the relaunch continues from 'all victims have exited'". A new process that
    // happens to get the victim's pid is not the victim: the wait is over, and the new process is
    // "another non-EXTERNAL instance", so nothing is launched.
    func testVictimIsIdentifiedByPidAndStartTime() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.refusesQuit = [Sim.word]
        sim.start()
        let old = sim.coldStart(Sim.word)
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(25)
        XCTAssertEqual(sim.row(Sim.word).status, .waitingQuit)

        sim.exit(old, notify: false)
        let reused = addInstance(sim, Sim.word, pid: old.pid, start: sim.world.now,
                                 env: .readable(tz: nil, hasTZFILE: false))
        sim.send(.procsChanged)
        XCTAssertNotEqual(sim.row(Sim.word).status, .waitingQuit, "the victim is gone, whatever its pid is used for now")
        sim.advance(120)

        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertEqual(Set(sim.terminated), [old], "the process that took over the pid is never asked to quit")
        XCTAssertTrue(sim.state.intents.isEmpty)
        XCTAssertTrue(sim.state.ledger.isEmpty)
        XCTAssertEqual(sim.status(reused), .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch)
    }

    // MARK: - 7. Ledger hygiene

    // Plan section 4: the ledger maps (pid, start time) to what the tool passed when it started that
    // process. Plan section 9, tool start: "drop the ledger entries of dead processes". An entry
    // must not outlive its process, and the entries of other processes must stay.
    func testLedgerEntryDisappearsWhenItsProcessExits() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        launch(sim, Sim.chrome)
        launch(sim, Sim.word)
        let chrome = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        let word = try XCTUnwrap(sim.instances(Sim.word).first?.key)
        XCTAssertEqual(Set(sim.state.ledger.keys), [chrome, word])
        sim.advance(30)

        sim.exit(chrome)
        XCTAssertEqual(Set(sim.state.ledger.keys), [word])
        XCTAssertEqual(sim.row(Sim.chrome).status, .notRunning)
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // Plan section 4: the ledger key is (pid, start time), because "in the ledger" has to mean "this
    // tool started this very process". A later process with the same pid is a cold start like any other.
    func testProcessReusingThePidOfADeadLedgeredProcessIsNotTheToolsOwn() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.start()
        launch(sim, Sim.word)
        let own = try XCTUnwrap(sim.instances(Sim.word).first?.key)
        XCTAssertEqual(sim.status(own), .active(.injected))
        sim.advance(100)
        sim.clearActions()

        // Word exits; the Word the user then starts from the Dock gets the same pid from the kernel.
        sim.exit(own, notify: false)
        let reused = addInstance(sim, Sim.word, pid: own.pid, start: sim.world.now, env: .unreadable)
        sim.send(.procsChanged)

        XCTAssertTrue(sim.state.ledger.isEmpty)
        XCTAssertFalse(isActive(sim.row(Sim.word).status))
        XCTAssertEqual(sim.terminated, [reused], "a cold start outside the tool, repaired like any other")
        sim.advance(30)
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.state.ledger.count, 1)
        XCTAssertNil(sim.state.ledger[own])
        XCTAssertNil(sim.state.ledger[reused])
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // Plan section 9, tool start: "drop the ledger entries of dead processes" (so those of live
    // processes stay), and "the first enumeration is treated as 'a new process appeared'".
    // Plan section 14, walk-through: "after the tool was updated or restarted, old apps are not restarted by mistake".
    func testLedgerSurvivesAToolRestartOnlyForTheVeryProcessItNames() {
        let sim = Sim()
        sim.envUnreadable = [Sim.word, Sim.notes]
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.rule(Sim.notes, .follow, enforce: .ask)
        let t = sim.world.now

        // What the previous run of the tool left on disk.
        // Word: started by the tool five seconds ago and still running.
        let word = addInstance(sim, Sim.word, pid: 301, start: t - 5, env: .unreadable)
        sim.state.ledger[word] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: t - 5)
        // Notes: the process the tool started is gone, and an unrelated Notes has its pid now.
        sim.state.ledger[ProcKey(pid: 302, start: t - 5000)] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: t - 5000)
        let otherNotes = addInstance(sim, Sim.notes, pid: 302, start: t - 100, env: .unreadable)
        // An app that is not running at all any more.
        sim.state.ledger[ProcKey(pid: 303, start: t - 900)] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: t - 900)

        sim.start()
        sim.advance(120)

        XCTAssertEqual(Set(sim.state.ledger.keys), [word])
        XCTAssertEqual(sim.status(word), .active(.injected))
        XCTAssertTrue(sim.terminated.isEmpty, "Word is young and the only instance, but the tool started it")
        XCTAssertEqual(sim.status(otherNotes), .needsRelaunch, "same pid, another process: not the tool's own")
        XCTAssertEqual(sim.row(Sim.notes).status, .needsRelaunch)
    }

    // Plan section 9, observe: automatic repair is only for a process that is "not in the ledger";
    // "zone, rule and scope changes always end in NEEDS_RELAUNCH". Plan section 9, tool start: "the
    // first enumeration is treated as 'a new process appeared'". An instance the tool started in an
    // earlier run is therefore flagged, not restarted, when the zone to follow has changed meanwhile.
    func testInstanceStartedInAnEarlierRunIsNeverRepairedAutomatically() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        let t = sim.world.now
        let own = addInstance(sim, Sim.chrome, pid: 311, start: t - 4, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))
        sim.state.ledger[own] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: t - 4)
        sim.config.manualZone = "America/Los_Angeles"

        sim.start()
        sim.advance(120)

        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
        XCTAssertNotNil(sim.state.ledger[own])
        XCTAssertEqual(sim.status(own), .needsRelaunch)
        XCTAssertEqual(sim.row(Sim.chrome).status, .needsRelaunch)
    }

    // MARK: - 8. Arguments

    // Plan section 4: the ledger keeps "the TZ and the arguments the tool passed when it started the
    // process"; plan section 9, launch: recorded "together with the arguments". They are kept so that
    // a later relaunch of that instance can pass them again. Plan section 9, launch: "Chromium-family
    // apps get --restore-last-session when they are restarted".
    func testArgumentsPassedAtLaunchAreReplayedOnEveryRelaunch() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        launch(sim, Sim.chrome, args: ["--profile-directory=Work"])
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.launches.first?.arguments, ["--profile-directory=Work"], "a first start adds no restore flag")
        let first = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        XCTAssertEqual(sim.state.ledger[first]?.args, ["--profile-directory=Work"])

        for (round, zone) in ["America/Los_Angeles", "Europe/Berlin"].enumerated() {
            changeZone(sim, to: zone)
            sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
            sim.advance(30)
            XCTAssertEqual(sim.launches.count, round + 2)
            guard let reopen = sim.launches.last, sim.launches.count == round + 2 else { return }
            XCTAssertEqual(reopen.environment["TZ"], zone)
            XCTAssertEqual(reopen.arguments.sorted(), ["--profile-directory=Work", restoreFlag].sorted(),
                           "relaunch \(round + 1): the arguments of the first start plus exactly one restore flag")
            XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        }
    }

    // Plan section 9, launch: "Chromium-family apps get --restore-last-session when they are
    // restarted". Plan section 9, session restore: Firefox and Safari have no such switch.
    func testRestoreFlagIsAddedOnlyWhenAChromiumFamilyAppIsRelaunched() {
        let chromiumFamily = [Sim.chrome, "com.microsoft.edgemac"]
        let others = [Sim.firefox, Sim.safari, Sim.word]
        for b in chromiumFamily + others {
            let sim = Sim()
            sim.rule(b, .follow, enforce: .ask)
            sim.start()
            launch(sim, b)
            XCTAssertEqual(sim.launches.count, 1, b)
            XCTAssertEqual(sim.launches.first?.arguments, [], "\(b): a first start gets no arguments from the tool")

            changeZone(sim, to: "America/Los_Angeles")
            sim.send(.userRelaunch(bundleID: b, urls: []))
            sim.advance(30)
            XCTAssertEqual(sim.launches.count, 2, b)
            guard sim.launches.count == 2 else { continue }
            XCTAssertEqual(sim.launches[1].arguments, chromiumFamily.contains(b) ? [restoreFlag] : [], b)
        }
    }
}
