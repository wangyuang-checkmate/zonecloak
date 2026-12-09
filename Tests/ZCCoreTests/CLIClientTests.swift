import XCTest
@testable import ZCCore

/// The command line against a real store on disk, with the app's side played by a `Service`
/// that is pumped from the client's own waiting loop.
final class CLIClientTests: XCTestCase {
    private var root: URL!
    private var clientStore: Store!
    private var appStore: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service?
    private var clock: Timestamp = 1_000_000
    private var startCalls = 0
    private var restoreCalls = 0
    /// Starts that are accepted by the system and come to nothing: no app ever takes the lock.
    private var startsThatComeToNothing = 0
    /// Called whenever time passes for the command line, with the time it is then.
    private var whileWaiting: ((Timestamp) -> Void)?
    /// launchd's job for the agent, as the command line finds it each time it would start the app.
    private var agentJob = AgentJob.notInstalled
    private var jobLooks = 0
    /// Kickstarts of the job: how many, whether launchd takes them, how long its agent takes to
    /// come up, and how many come to nothing.
    private var kickstarts = 0
    private var launchdRefuses = false
    private var launchdStartsAfter = 0.0
    private var kickstartsThatComeToNothing = 0
    private var launchdStartsAt: Timestamp?

    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-cli-\(UUID().uuidString)", isDirectory: true)
        clientStore = Store(home: root)
        appStore = Store(home: root)
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        service = nil
        clock = platform.clock
        startCalls = 0
        restoreCalls = 0
        startsThatComeToNothing = 0
        whileWaiting = nil
        agentJob = .notInstalled
        jobLooks = 0
        kickstarts = 0
        launchdRefuses = false
        launchdStartsAfter = 0
        kickstartsThatComeToNothing = 0
        launchdStartsAt = nil
    }

    override func tearDownWithError() throws {
        appStore.releaseLock()
        clientStore.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    /// The app starts: it takes the lock and serves the inbox.
    private func startApp() throws {
        try appStore.prepare()
        XCTAssertTrue(appStore.acquireLock(role: .app))
        let made = Service(store: appStore, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        made.start()
        service = made
    }

    private func run(_ arguments: String..., appAnswers: Bool = true, startSucceeds: Bool = true) -> CLIClient.Result {
        let environment = CLIClient.Environment(
            arguments: arguments, store: clientStore, version: "0.1.0", language: .en,
            now: { [unowned self] in self.clock },
            sleep: { [unowned self] seconds in
                // Time passes for everybody, and the app gets a turn.
                self.clock += seconds
                self.whileWaiting?(self.clock)
                if let due = self.launchdStartsAt, self.clock >= due {
                    self.launchdStartsAt = nil
                    try? self.startApp()
                }
                guard appAnswers, let service = self.service else { return }
                service.pollInbox()
                self.platform.advance(seconds)
                service.tick()
            },
            homeDirectory: "/nonexistent/home",
            agentJob: { [unowned self] in
                self.jobLooks += 1
                return self.agentJob
            },
            kickstartJob: { [unowned self] in
                self.kickstarts += 1
                let waiting = (try? FileManager.default.contentsOfDirectory(atPath: self.clientStore.inboxURL.path)) ?? []
                XCTAssertEqual(waiting.filter(CLIProtocol.isRequestFileName).count, 1, "the request is in the inbox before launchd is asked")
                guard !self.launchdRefuses else { return false }
                if self.kickstartsThatComeToNothing > 0 {
                    self.kickstartsThatComeToNothing -= 1
                    return true
                }
                // launchd starts its agent, which comes up a moment later.
                if self.launchdStartsAfter > 0 {
                    self.launchdStartsAt = self.clock + self.launchdStartsAfter
                } else {
                    try? self.startApp()
                }
                return true
            },
            startApp: { [unowned self] in
                self.startCalls += 1
                let waiting = (try? FileManager.default.contentsOfDirectory(atPath: self.clientStore.inboxURL.path)) ?? []
                XCTAssertEqual(waiting.filter(CLIProtocol.isRequestFileName).count, 1, "the request is in the inbox before the app is started")
                guard startSucceeds else { return false }
                if self.startsThatComeToNothing > 0 {
                    self.startsThatComeToNothing -= 1
                    return true
                }
                try? self.startApp()
                return true
            },
            restoreOffline: { [unowned self] store in
                self.restoreCalls += 1
                XCTAssertTrue(store.holdsLock, "the command line stands in for the app while it restores")
                return Service.restoreOffline(store: store, host: self.host, language: .en, now: self.clock)
            })
        return CLIClient.run(environment)
    }

    private func inbox() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: clientStore.inboxURL.path)) ?? []).sorted()
    }

    func testVersionAndUsageNeedNoApp() {
        XCTAssertEqual(run("version"), CLIClient.Result(exitCode: 0, output: "0.1.0"))
        let usage = run("frobnicate")
        XCTAssertEqual(usage.exitCode, CLIExit.usage)
        XCTAssertTrue(usage.output.contains("usage: zonecloak <command>"))
        XCTAssertEqual(run("zone", "GMT+8").exitCode, CLIExit.usage)
        XCTAssertEqual(startCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clientStore.inboxURL.path), "nothing was touched")
    }

    func testQuitWhenNothingRuns() {
        XCTAssertEqual(run("quit"), CLIClient.Result(exitCode: 0, output: "ZoneCloak isn't running"))
        XCTAssertEqual(startCalls, 0, "quitting must not start the app")
        XCTAssertEqual(inbox(), [])
    }

    func testACommandStartsTheAppWhenItIsNotRunning() {
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result, CLIClient.Result(exitCode: 0, output: "zone set to Asia/Tokyo"))
        XCTAssertEqual(startCalls, 1)
        XCTAssertEqual(service?.driver.config.manualZone, "Asia/Tokyo")
        XCTAssertEqual(inbox(), [])
    }

    func testTheRunningAppIsNotStartedAgain() throws {
        try startApp()
        XCTAssertEqual(run("zone", "Europe/Berlin").exitCode, 0)
        XCTAssertEqual(run("status").exitCode, 0)
        XCTAssertEqual(startCalls, 0)
    }

    func testAnAppThatCannotBeStartedIsReportedAtOnce() {
        let result = run("status", startSucceeds: false)
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.error, output: "ZoneCloak couldn't be started"))
        XCTAssertEqual(inbox(), [], "the request is taken back")
    }

    func testNoAnswerEndsInATimeoutAndTakesTheRequestBack() throws {
        try startApp()
        let before = clock
        let result = run("status", appAnswers: false)
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak isn't responding"))
        XCTAssertGreaterThanOrEqual(clock - before, 30)
        XCTAssertLessThan(clock - before, 31)
        XCTAssertEqual(inbox(), [])
    }

    func testACommandThatArrivesWhileTheAppIsLeavingStartsItAgain() throws {
        // The old app still holds the lock when the command line looks, so the command line does
        // not start anything. A moment later the app is gone, without having seen the request.
        try appStore.prepare()
        let leaving = Store(home: root)
        XCTAssertTrue(leaving.acquireLock(role: .app))
        let gone = clock + 0.5
        whileWaiting = { now in if now >= gone { leaving.releaseLock() } }
        let before = clock
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result, CLIClient.Result(exitCode: 0, output: "zone set to Asia/Tokyo"))
        XCTAssertEqual(startCalls, 1, "started once the old app was seen to be gone")
        XCTAssertLessThan(clock - before, 5, "and not after waiting for an answer that could never come")
        XCTAssertEqual(inbox(), [])
    }

    func testAnAppThatTookTheRequestAndLeftIsNotWaitedForUntilTheTimeout() throws {
        // It died while it was working on the request: no answer will ever be written.
        try startApp()
        let dies = clock + 2
        whileWaiting = { [unowned self] now in
            guard now >= dies, self.appStore.holdsLock else { return }
            _ = self.appStore.takeRequests(now: now)
            self.appStore.releaseLock()
        }
        let before = clock
        let result = run("relaunch", "--all", appAnswers: false)
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak isn't responding"))
        XCTAssertLessThan(clock - before, 6, "the command's own limit is 110 s")
        XCTAssertEqual(startCalls, 0, "the request is not sent a second time: it may have been half carried out")
    }

    func testAStartThatComesToNothingIsRepeated() {
        // The system accepted the start and no app ever took the state directory.
        startsThatComeToNothing = 1
        let before = clock
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result, CLIClient.Result(exitCode: 0, output: "zone set to Asia/Tokyo"))
        XCTAssertEqual(startCalls, 2)
        XCTAssertGreaterThanOrEqual(clock - before, 10, "a start is given ten seconds before it counts as lost")
        XCTAssertLessThan(clock - before, 13)
    }

    func testAnAppThatNeverComesUpIsStartedThreeTimesAtMost() {
        startsThatComeToNothing = 100
        let before = clock
        let result = run("status")
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak isn't responding"))
        XCTAssertEqual(startCalls, 3)
        XCTAssertGreaterThanOrEqual(clock - before, 30)
        XCTAssertLessThan(clock - before, 31)
        XCTAssertEqual(inbox(), [], "the request is taken back")
    }

    func testExitCodesTravelThroughTheFiles() throws {
        try startApp()
        XCTAssertEqual(run("zone", "Asia/Tokyo").exitCode, 0)
        XCTAssertEqual(run("rule", "set", "chrome").exitCode, 0)
        platform.coldStart(FakePlatform.chrome)
        let refused = run("open", "chrome", "https://example.com/")
        XCTAssertEqual(refused.exitCode, CLIExit.refused)
        let restarted = run("open", "chrome", "https://example.com/", "--restart")
        XCTAssertEqual(restarted, CLIClient.Result(exitCode: 0, output: "restarted Chrome (Asia/Tokyo)"))
        XCTAssertEqual(platform.launches.last?.urls, ["https://example.com/"])

        platform.install(FakePlatform.word, name: "Word")
        XCTAssertEqual(run("rule", "set", "com.microsoft.Word").exitCode, 0)
        platform.refusesQuit = [FakePlatform.word]
        platform.coldStart(FakePlatform.word)
        XCTAssertEqual(run("relaunch", "com.microsoft.Word").exitCode, CLIExit.didNotQuit)
    }

    func testRestoreWorksWithoutTheApp() throws {
        // A journal left by an earlier run of the app.
        try clientStore.prepare()
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
        try clientStore.saveManifest(manifest)
        var config = Config(manualZone: "Asia/Tokyo")
        config.startAtLogin = true
        try clientStore.saveConfig(config)
        host.external[.loginItem] = .bool(true)

        let result = run("restore", "--wait")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("changes undone: 1"), result.output)
        XCTAssertEqual(restoreCalls, 1)
        XCTAssertEqual(startCalls, 0, "uninstalling must not start the app")
        XCTAssertNil(host.external[.loginItem])
        XCTAssertFalse(clientStore.isLocked(), "the lock is given back")
        if case .value(let saved) = clientStore.loadConfig(now: clock) {
            XCTAssertFalse(saved.enabled)
            XCTAssertFalse(saved.startAtLogin)
        } else {
            XCTFail("the configuration is still there")
        }
        if case .value(let saved) = clientStore.loadManifest(now: clock) { XCTAssertTrue(saved.entries.isEmpty) }
    }

    func testRestoreWithoutTheAppReportsConflicts() throws {
        try clientStore.prepare()
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
        try clientStore.saveManifest(manifest)
        host.external[.loginItem] = .string("something else")
        XCTAssertEqual(run("restore").exitCode, CLIExit.conflicts)
        XCTAssertEqual(host.external[.loginItem], .string("something else"))
    }

    func testRestoreGoesThroughTheAppWhenItRuns() throws {
        try startApp()
        XCTAssertEqual(run("autostart", "on").exitCode, 0)
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        XCTAssertEqual(run("restore").exitCode, 0)
        XCTAssertEqual(restoreCalls, 0)
        XCTAssertNil(host.external[.loginItem])
    }

    func testTimeoutsLeaveRoomForTheAppsOwnDeadlines() {
        let timing = Timing()
        let restart = timing.quitTimeout + timing.reopenDelay + timing.launchTimeout + 10
        XCTAssertLessThan(restart, CLIClient.timeout(for: .relaunch(app: "a.b")))
        XCTAssertLessThan(Service.quitDrain, CLIClient.timeout(for: .quit(handover: true)))
    }

    // MARK: launchd's job runs the agent (field review INST-3, RT-2)

    /// launchd has the agent's job, switched on, for this state directory, with a program that is there.
    private var launchdsJob: AgentJob {
        AgentJob(file: AgentJobFile(program: "/bin/sh", environment: ["ZC_STARTED_BY": "launchd", "ZC_HOME": root.path]),
                 loaded: true, switchedOff: false)
    }

    /// Back to a Mac where nothing runs, between two commands of one test.
    private func stopApp() {
        service = nil
        appStore.releaseLock()
        startCalls = 0
        kickstarts = 0
    }

    func testACommandHasLaunchdStartItsAgentRatherThanStartingASecondOne() {
        // Right after the installer loaded the job: an instance of the command line's own would
        // take the lock, launchd's agent would leave and come back every ten seconds.
        agentJob = launchdsJob
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result, CLIClient.Result(exitCode: 0, output: "zone set to Asia/Tokyo"))
        XCTAssertEqual(kickstarts, 1)
        XCTAssertEqual(startCalls, 0, "no instance of its own")
        XCTAssertEqual(inbox(), [])
    }

    func testAnAgentLaunchdStartsAMomentLaterIsWaitedFor() {
        agentJob = launchdsJob
        launchdStartsAfter = 4
        let before = clock
        let result = run("status")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(kickstarts, 1, "a start is given ten seconds before it counts as lost")
        XCTAssertEqual(startCalls, 0)
        XCTAssertGreaterThanOrEqual(clock - before, 4)
        XCTAssertLessThan(clock - before, 5)
    }

    func testAKickstartThatComesToNothingIsRepeatedThreeTimesAtMost() {
        agentJob = launchdsJob
        kickstartsThatComeToNothing = 100
        let result = run("status")
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak isn't responding"))
        XCTAssertEqual(kickstarts, 3)
        XCTAssertEqual(startCalls, 0)
        XCTAssertEqual(jobLooks, 3, "the job is looked at again before every start")
        XCTAssertEqual(inbox(), [], "the request is taken back")
    }

    func testAJobWhoseAgentRunsAlreadyIsWaitedForAndNotKickstarted() {
        // Right after the installer loaded the job, launchd has started its agent (RunAtLoad),
        // which has not taken the state directory yet. Nothing is asked of launchd: what a
        // kickstart says of a job that runs is not relied on (review INSTALL-7).
        agentJob = launchdsJob
        agentJob.running = true
        launchdStartsAt = clock + 2
        let before = clock
        let result = run("status")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(kickstarts, 0)
        XCTAssertEqual(startCalls, 0, "and no instance of its own next to launchd's")
        XCTAssertEqual(jobLooks, 1)
        XCTAssertGreaterThanOrEqual(clock - before, 2)
        XCTAssertLessThan(clock - before, 3)
    }

    func testAJobThatRunsWithoutEverTakingTheStateDirectoryEndsInATimeout() {
        agentJob = launchdsJob
        agentJob.running = true
        let result = run("status")
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak isn't responding"))
        XCTAssertEqual(kickstarts, 0)
        XCTAssertEqual(startCalls, 0)
        XCTAssertEqual(jobLooks, 3, "looked at again as often as a start is tried")
        XCTAssertEqual(inbox(), [], "the request is taken back")
    }

    func testAJobThatStoppedRunningIsKickstartedAtTheNextLook() {
        // The agent that ran was on its way out: the next look finds the job not running.
        agentJob = launchdsJob
        agentJob.running = true
        whileWaiting = { [unowned self] _ in self.agentJob.running = false }
        let result = run("status")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(kickstarts, 1)
        XCTAssertEqual(startCalls, 0)
        XCTAssertEqual(jobLooks, 2)
    }

    func testAJobLaunchdRefusesToStartLeavesTheStartToTheCommandLine() {
        agentJob = launchdsJob
        launchdRefuses = true
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(kickstarts, 1)
        XCTAssertEqual(startCalls, 1, "started as before")
    }

    func testAJobThatDoesNotRunTheAgentIsLeftAlone() {
        let file = launchdsJob.file
        let jobs: [(AgentJob, String)] = [
            (.notInstalled, "no job: the installer has not run"),
            (AgentJob(file: file, loaded: false, switchedOff: false), "launchd does not have it"),
            (AgentJob(file: file, loaded: true, switchedOff: true), "switched off"),
            (AgentJob(file: file, loaded: true, switchedOff: nil), "whether it is switched off cannot be read"),
            (AgentJob(file: AgentJobFile(program: "/bin/sh"), loaded: true, switchedOff: false), "it runs the usual state directory, not this one"),
            (AgentJob(file: AgentJobFile(program: "/nonexistent/ZoneCloak.app/Contents/MacOS/zonecloak", environment: ["ZC_HOME": root.path]),
                      loaded: true, switchedOff: false), "its program is gone"),
        ]
        for (job, why) in jobs {
            stopApp()
            agentJob = job
            XCTAssertEqual(run("status").exitCode, 0, why)
            XCTAssertEqual(kickstarts, 0, why)
            XCTAssertEqual(startCalls, 1, why)
        }
    }

    func testNeitherQuitNorRestoreHasLaunchdStartAnything() throws {
        agentJob = launchdsJob
        XCTAssertEqual(run("quit"), CLIClient.Result(exitCode: 0, output: "ZoneCloak isn't running"))
        XCTAssertEqual(run("restore", "--wait").exitCode, 0)
        XCTAssertEqual(restoreCalls, 1)
        XCTAssertEqual(kickstarts, 0)
        XCTAssertEqual(startCalls, 0)
        XCTAssertEqual(jobLooks, 0)
    }
}
