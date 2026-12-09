import XCTest
@testable import ZCCore

/// A copy of the app that no installer put in place (opened from the release zip): no system
/// helper, no LaunchAgent. It changes nothing of the user's: it moves none of 0.2's files, switches
/// off none of 0.2's login item, makes none of its fixes (field review INST-1, INST-2). Installed
/// while it runs, it does what waited for the helper.
final class AgentInstallationTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!
    private var changes = 0
    /// How long the agent waited on its own thread (`AgentService.pause`), and what the Mac did meanwhile.
    private var paused = 0.0
    private var onPause: (() -> Void)?
    /// When the file of launchd's job was last written on this fake Mac; `nil`: there is none.
    private var jobFileWritten: Double?

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-install-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
        changes = 0
        paused = 0
        onPause = nil
        jobFileWritten = nil
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func service() -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                   startedByLaunchd: false, seed: 3)
        service.onChange = { [unowned self] in self.changes += 1 }
        service.pause = { [unowned self] in
            self.paused += $0
            self.onPause?()
        }
        service.jobFileStamp = { [unowned self] in self.jobFileWritten }
        service.start()
        return service
    }

    /// Lets time pass, waking the agent whenever it asked to be woken. It stops on an agent that
    /// keeps asking to be woken at the same moment.
    private func advance(_ service: AgentService, _ seconds: Double) {
        let end = host.mono + seconds
        var rounds = 0
        while host.mono < end {
            rounds += 1
            precondition(rounds < 100_000, "the agent keeps waking itself up")
            let next = min(end, max(host.wakeAt ?? end, host.mono))
            host.mono = next
            if let wake = host.wakeAt, wake <= host.mono {
                host.wakeAt = nil
                service.wake()
            } else if host.mono >= end {
                break
            }
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(name).path)
    }

    private let storedCity = "com.apple.preferences.timezone.selected_city"

    /// What 0.2.x leaves: its configuration with a rule, its state and its record, a zone it put
    /// into the login session, and its login item.
    private func leave02Behind() throws {
        var config = Config(manualZone: "Europe/Paris")
        config.rules["com.google.Chrome"] = Rule(mode: .follow)
        try store.saveConfig(config)
        try store.saveState(EngineState())
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .sessionEnv(name: "TZ"), prior: nil, ours: .string("Europe/Paris"), writtenAt: host.wall)])
        try store.saveManifest(manifest)
        host.outside[.sessionEnv(name: "TZ")] = .string("Europe/Paris")
        host.outside[.loginItem] = .bool(true)
        host.installed["com.google.Chrome"] = "/Applications/Google Chrome.app"
    }

    /// No pin file: no helper, and no connection to one either.
    private func uninstall() {
        host.helperIsInstalled = false
        host.helperAnswers = false
    }

    /// What the window, the menu and `zonecloak status` say of such a copy: not installed, and how
    /// to install it; nothing frozen, no Login Items to point to. Installed while it runs, it says
    /// what an installed copy says.
    func testACopyThatWasNeverInstalledSaysSo() throws {
        host.helperIsInstalled = false
        // Asked before its start (the menu is made first): not known yet, which is not "not installed".
        let early = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                 startedByLaunchd: false, seed: 4)
        XCTAssertNil(early.snapshot.helperInstalled)
        XCTAssertFalse(early.snapshot.whatToDo.contains(.install))
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertFalse(agent.snapshot.frozen)
        XCTAssertEqual(agent.snapshot.whatToDo, [.install])
        var answer: CLIResponse?
        agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000001", createdAt: host.wall, command: .status(json: false))) { answer = $0 }
        let text = try XCTUnwrap(answer?.output)
        XCTAssertTrue(text.hasPrefix("Not installed:"), text)
        agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000002", createdAt: host.wall, command: .status(json: true))) { answer = $0 }
        let report = try JSONDecoder().decode(AgentStatusReport.self, from: Data(try XCTUnwrap(answer?.output).utf8))
        XCTAssertEqual(report.helperInstalled, false)
        XCTAssertFalse(report.frozen)
        // Installed now: the next look tells.
        host.helperIsInstalled = true
        advance(agent, 10)
        XCTAssertEqual(agent.snapshot.helperInstalled, true)
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.install))
    }

    func testACopyThatWasNeverInstalledChangesNothingOfTheUsers() throws {
        try leave02Behind()
        uninstall()
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        // Past two rounds of the agent's fix check, which comes every ten minutes.
        advance(agent, 1_300)
        XCTAssertFalse(agent.helperIsInstalled)
        // 0.2's files, its zone in the session and its login item stay, for the installer: it
        // hands 0.2's list to the helper only when it finds them.
        for name in ["config.json", "state.json", "manifest.json"] { XCTAssertTrue(exists(name), name) }
        XCTAssertNil(store.loadMigratedProtected())
        XCTAssertEqual(agent.state.migrationNotes, [])
        XCTAssertEqual(host.outside[.loginItem], .bool(true))
        XCTAssertEqual(host.outside[.sessionEnv(name: "TZ")], .string("Europe/Paris"))
        // No fix: the stored city and the region format are the user's.
        XCTAssertEqual(host.userCities, [storedCity: Data([1])])
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertTrue(agent.state.fixes.record.entries.isEmpty)
        XCTAssertTrue(host.lines.contains("the system helper is not installed: nothing of 0.2 is moved and no fix is made until it is"),
                      "\(host.lines)")
    }

    func testOnceTheHelperIsInstalledWhatWaitedForItIsDone() throws {
        try leave02Behind()
        uninstall()
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        advance(agent, 30)
        let before = changes
        // The installer runs while this copy runs.
        host.helperIsInstalled = true
        host.helperAnswers = true
        advance(agent, 6)
        XCTAssertTrue(agent.helperIsInstalled, "looked at again within a heartbeat")
        XCTAssertGreaterThan(changes, before, "the window hears of it")
        XCTAssertTrue(host.lines.contains("the system helper is installed now"))
        // The move from 0.2: the list for the installer, the notes, 0.2's outside changes taken back.
        XCTAssertEqual(store.loadMigratedProtected()?.protectedApps.map(\.bundlePath), ["/Applications/Google Chrome.app"])
        XCTAssertEqual(agent.state.migrationNotes, [.chosenZoneReplaced])
        XCTAssertFalse(exists("config.json"))
        XCTAssertNil(host.outside[.loginItem])
        XCTAssertNil(host.outside[.sessionEnv(name: "TZ")])
        // The fixes: the stored city goes at once; the region format follows the exit once it is confirmed.
        XCTAssertEqual(host.userCities, [:])
        advance(agent, 60)
        XCTAssertEqual(host.region, "zh-Hans_JP")
    }

    func testAnInstalledAgentMovesFrom02AtItsStart() throws {
        // As before: launchd starts the agent once the installer has put the helper in place.
        try leave02Behind()
        let agent = service()
        XCTAssertTrue(agent.helperIsInstalled)
        XCTAssertNotNil(store.loadMigratedProtected())
        XCTAssertFalse(exists("config.json"))
        XCTAssertFalse(host.lines.contains { $0.contains("not installed") })
    }

    func testAHelperThatIsTakenAwayTakesTheFixesWithIt() {
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.userCities, [:])
        let before = changes
        // The system helper was uninstalled; this copy of the app was left running.
        uninstall()
        advance(agent, 6)
        XCTAssertFalse(agent.helperIsInstalled)
        XCTAssertGreaterThan(changes, before)
        XCTAssertTrue(host.lines.contains("the system helper is not installed any more: ZoneCloak makes none of its fixes"))
        // The system writes the stored city back (the zone was set by hand): it stays.
        host.userCities = [storedCity: Data([2])]
        advance(agent, 1_300)
        XCTAssertEqual(host.userCities, [storedCity: Data([2])])
    }

    // MARK: Installed while it runs: the agent goes to launchd's job (review WINDOW-4)

    /// launchd has the agent's job, switched on, for this state directory, with a program that is there.
    private func launchdsJob(running: Bool = false) -> AgentJob {
        AgentJob(file: AgentJobFile(program: "/bin/sh", environment: ["ZC_STARTED_BY": "launchd", "ZC_HOME": home.path]),
                 loaded: true, switchedOff: false, running: running)
    }

    /// The requests waiting in the inbox, as the next agent would find them (looked at, not taken).
    private func waiting() -> [CLICommand] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: store.inboxURL.path)) ?? []).filter(CLIProtocol.isRequestFileName)
        return names.sorted().compactMap { name in
            (try? Data(contentsOf: store.inboxURL.appendingPathComponent(name))).flatMap { try? CLIProtocol.decode($0, now: host.wall) }?.command
        }
    }

    /// A copy opened from the download, with its window open, while the installer has not run.
    private func copyFromTheDownload(windowOpen: Bool = true) -> AgentService {
        uninstall()
        host.windowOpen = windowOpen
        let agent = service()
        advance(agent, 30)
        XCTAssertEqual(host.jobLooks, 0, "without the system helper there is no job to look for")
        return agent
    }

    /// The installer has put the helper in place.
    private func installHelper() {
        host.helperIsInstalled = true
        host.helperAnswers = true
    }

    func testACopyInstalledWhileItRunsLeavesTheAgentToLaunchdsJobWithItsWindow() {
        let agent = copyFromTheDownload()
        // The installer: first the helper and its pin file, the agent's job some seconds later.
        installHelper()
        advance(agent, 12)
        XCTAssertTrue(agent.helperIsInstalled)
        XCTAssertGreaterThan(host.jobLooks, 0, "looked for with every look for the helper")
        XCTAssertFalse(agent.leftToJob, "no job yet: nothing changes")
        XCTAssertEqual(host.kickstarts, 0)
        host.agentJob = launchdsJob()
        var atKickstart: (heldLock: Bool, waiting: [CLICommand])?
        host.onKickstart = { [unowned self] in atKickstart = (self.store.holdsLock, self.waiting()) }
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob, "within one look of the job being there")
        XCTAssertEqual(host.kickstarts, 1)
        // The order of `LaunchPolicy.leaveToJob`: the wish, the lock, then launchd.
        XCTAssertEqual(atKickstart?.heldLock, false, "launchd's agent finds the state directory free")
        XCTAssertEqual(atKickstart?.waiting, [.showWindow(page: nil)], "and the wish for the window in the inbox")
        XCTAssertEqual(host.leftToJob.count, 1)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
        XCTAssertEqual(host.leftToJob.first?.heldLock, false)
        XCTAssertFalse(store.holdsLock)
        XCTAssertTrue(host.lines.contains("launchd's job runs the agent for this state directory now: this process leaves, and asks it for its window"),
                      "\(host.lines)")
        XCTAssertEqual(host.terminated, 0, "no quit: nothing is thawed, nobody is told that it shuts down")
    }

    func testAnAgentThatLeftTouchesNothingAnyMore() throws {
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
        // Whatever still runs before the process has ended: the state directory is the job's agent's.
        let state = try Data(contentsOf: store.agentStateURL)
        let sent = host.sent.count
        let looks = host.jobLooks
        try store.submit(CLIRequest(id: UUID().uuidString, createdAt: host.wall, command: .status(json: false)))
        try Data("the job's agent wrote this".utf8).write(to: store.agentStateURL)
        agent.pollInbox()
        agent.notice(.networkChanged)
        advance(agent, 20)
        XCTAssertEqual(waiting().count, 2, "its wish and the command line's request wait for the job's agent")
        XCTAssertTrue(waiting().contains(.showWindow(page: nil)))
        XCTAssertTrue(waiting().contains(.status(json: false)))
        // Past two rounds of the fix check.
        advance(agent, 1_300)
        XCTAssertEqual(try Data(contentsOf: store.agentStateURL), Data("the job's agent wrote this".utf8))
        XCTAssertEqual(host.sent.count, sent, "nothing more is asked of the helper")
        XCTAssertEqual(host.jobLooks, looks)
        XCTAssertEqual(host.leftToJob.count, 1)
        XCTAssertEqual(state.isEmpty, false, "the state went to disk before it left")
    }

    func testWithItsWindowClosedTheJobsAgentIsAskedForNone() {
        let agent = copyFromTheDownload(windowOpen: false)
        installHelper()
        host.agentJob = launchdsJob()
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, false)
        XCTAssertEqual(waiting(), [])
        XCTAssertTrue(host.lines.contains("launchd's job runs the agent for this state directory now: this process leaves"), "\(host.lines)")
    }

    /// launchd's agent takes the state directory this copy let go of: a live app of another pid in
    /// the lock's note.
    private func launchdsAgentTakesTheDirectory() -> Store {
        let other = Store(home: home)
        XCTAssertTrue(other.acquireLock())
        try? Data("app 1\n".utf8).write(to: store.lockURL)
        return other
    }

    func testAJobWhoseAgentRunsAlreadyIsNotStartedAgain() {
        // launchd started the job's agent when the installer loaded it (RunAtLoad): it is on its
        // way to the state directory, takes it once this copy lets go, and launchd is asked
        // nothing (review INSTALL-7).
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob(running: true)
        var taker: Store?
        onPause = { [unowned self] in
            XCTAssertFalse(self.store.holdsLock, "the directory is let go before the job's agent is waited for")
            if taker == nil, self.paused >= 0.3 { taker = self.launchdsAgentTakesTheDirectory() }
        }
        advance(agent, 6)
        taker?.releaseLock()
        XCTAssertNotNil(taker)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertFalse(store.holdsLock)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testAJobSeenRunningWhileThisCopyHeldTheDirectoryIsStartedWhenNobodyTakesIt() {
        // While this copy holds the state directory, the only process of the job's that can be
        // seen running is launchd's agent bouncing off it. Caught on its way out, it takes
        // nothing: without a kickstart nobody would hold the directory until launchd's next start,
        // ten seconds later (second review round).
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob(running: true)
        var atKickstart: (heldLock: Bool, paused: Double, waiting: [CLICommand])?
        host.onKickstart = { [unowned self] in atKickstart = (self.store.holdsLock, self.paused, self.waiting()) }
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 1, "nobody took the directory: launchd is asked to start its job")
        XCTAssertEqual(atKickstart?.heldLock, false)
        XCTAssertEqual(atKickstart?.paused ?? 0, LaunchPolicy.bounceWait, accuracy: 0.01, "after the bouncing agent had its time to take it")
        XCTAssertEqual(atKickstart?.waiting, [.showWindow(page: nil)])
        XCTAssertEqual(host.leftToJob.count, 1)
        XCTAssertFalse(store.holdsLock)
    }

    func testAJobThatDoesNotRunTheAgentChangesNothing() {
        let file = launchdsJob().file
        let jobs: [(AgentJob, String)] = [
            (.notInstalled, "no job"),
            (AgentJob(file: file, loaded: false, switchedOff: true), "launchd does not have it, and it is switched off"),
            (AgentJob(file: file, loaded: false, switchedOff: nil), "launchd does not have it, and its switch cannot be read"),
            (AgentJob(file: file, loaded: true, switchedOff: true, running: true), "switched off"),
            (AgentJob(file: file, loaded: true, switchedOff: nil, running: true), "whether it is switched off cannot be read"),
            (AgentJob(file: AgentJobFile(program: "/bin/sh"), loaded: true, switchedOff: false, running: true), "it runs another state directory"),
            (AgentJob(file: AgentJobFile(program: "/nonexistent/ZoneCloak.app/Contents/MacOS/zonecloak", environment: ["ZC_HOME": home.path]),
                      loaded: true, switchedOff: false), "its program is gone"),
        ]
        let agent = copyFromTheDownload()
        installHelper()
        for (job, why) in jobs {
            host.agentJob = job
            let looks = host.jobLooks
            let sent = host.sent.count
            // Another answer is seen within a minute (the looks had slowed down by then), and
            // looked at eagerly for the next.
            advance(agent, 125)
            XCTAssertGreaterThanOrEqual(host.jobLooks, looks + 10, why)
            XCTAssertFalse(agent.leftToJob, why)
            XCTAssertTrue(store.holdsLock, why)
            XCTAssertGreaterThan(host.sent.count, sent, "\(why): it goes on as the agent")
        }
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertEqual(host.bootstraps, 0)
        XCTAssertEqual(host.leftToJob.count, 0)
        XCTAssertEqual(waiting(), [])
    }

    func testWithoutTheSystemHelperNoJobIsLookedFor() {
        // A job left behind by an installation whose helper is gone: this copy changes nothing.
        let agent = copyFromTheDownload()
        host.agentJob = launchdsJob()
        advance(agent, 120)
        XCTAssertEqual(host.jobLooks, 0)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(store.holdsLock)
    }

    func testLaunchdsOwnAgentLooksForNoJob() {
        host.agentJob = launchdsJob(running: true)
        let agent = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                 startedByLaunchd: true, seed: 3)
        agent.start()
        advance(agent, 120)
        XCTAssertEqual(host.jobLooks, 0)
        XCTAssertFalse(agent.leftToJob)
        // 0.4.1 (U15.1 A): it is the job, and the window asks nothing of Login Items.
        XCTAssertEqual(agent.jobStanding, .isTheJob)
        XCTAssertTrue(agent.snapshot.whatToDo.filter(jobAdvice.contains).isEmpty, "\(agent.snapshot.whatToDo)")
        agent.windowShown()
        agent.checkAgentJobAgain()
        advance(agent, 10)
        XCTAssertEqual(host.jobLooks, 0, "nothing to look at, however often the window is opened")
        XCTAssertEqual(host.kickstarts + host.bootstraps, 0)
    }

    /// What the window says about launchd's job (0.4.1, U15.1 A).
    private let jobAdvice: Set<Advice> = [.enableAgentInLoginItems, .agentJobNotRunning, .restoreAgentJob]

    func testAnInstalledCopyOpenedByHandLeavesOnceTheJobIsSwitchedOnAgain() {
        // The job was switched off in Login Items, the app opened by hand: it is the agent
        // (`LaunchPolicy.firstStart`), and the window asks for the login item. Switched on, launchd
        // runs the job, and this copy leaves the agent to it.
        var job = launchdsJob()
        job.switchedOff = true
        host.agentJob = job
        host.windowOpen = true
        let agent = service()
        advance(agent, 60)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.enableAgentInLoginItems))
        // By then the job was looked at once a minute: this copy leaves within a minute.
        host.agentJob = launchdsJob(running: true)
        advance(agent, 66)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testAJobLaunchdRefusesToStartLeavesThisCopyTheAgentAndIsAskedAgainLaterEachTimeWithoutEnd() {
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        advance(agent, 6)
        XCTAssertEqual(host.kickstarts, 1)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(store.holdsLock, "it took the state directory again")
        XCTAssertEqual(waiting(), [], "the wish for a window that is open here is taken back")
        XCTAssertEqual(host.leftToJob.count, 0)
        func again(_ seconds: Int) -> String { "launchd did not start its job: this process stays the agent, and asks again in \(seconds) s" }
        XCTAssertTrue(host.lines.contains(again(10)), "\(host.lines)")
        // What the window says: the job does not run, with what to do about it.
        XCTAssertEqual(agent.jobStanding, .refused)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.agentJobNotRunning), "\(agent.snapshot.whatToDo)")
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.enableAgentInLoginItems), "it is switched on")
        XCTAssertTrue(host.lines.contains("launchd's job for the agent: refused"), "\(host.lines)")
        // It goes on as the agent, and leaves launchd alone for some seconds: the refusal may be
        // the installer's, which waits some twenty for this copy to leave. The job is still looked
        // at meanwhile, so that the window says what is true.
        let sent = host.sent.count
        let looks = host.jobLooks
        advance(agent, 8)
        XCTAssertGreaterThan(host.sent.count, sent)
        XCTAssertEqual(host.kickstarts, 1)
        XCTAssertGreaterThan(host.jobLooks, looks)
        advance(agent, 7)
        XCTAssertEqual(host.kickstarts, 2)
        // Refused again: a minute on, five minutes on, then every fifteen minutes, without end.
        // Up to 0.4.0 the fourth refusal was the last for the rest of the run.
        for (wait, kickstarts) in [(50.0, 2), (10, 3), (290, 3), (10, 4), (890, 4), (10, 5), (890, 5), (10, 6)] {
            advance(agent, wait)
            XCTAssertEqual(host.kickstarts, kickstarts, "after another \(wait) s")
        }
        XCTAssertEqual(host.lines.filter { $0 == again(10) }.count, 1)
        XCTAssertEqual(host.lines.filter { $0 == again(60) }.count, 1)
        XCTAssertEqual(host.lines.filter { $0 == again(300) }.count, 1)
        XCTAssertEqual(host.lines.filter { $0 == again(900) }.count, 3)
        XCTAssertFalse(host.lines.contains { $0.contains("does not ask again") }, "\(host.lines)")
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(store.holdsLock)
        XCTAssertEqual(waiting(), [])
        XCTAssertEqual(agent.jobStanding, .refused)
    }

    func testAfterFourRefusalsAnotherAnswerFromLaunchdIsTakenAtOnce() {
        // Refused four times (the last pause fifteen minutes), then switched off and on again in
        // Login Items: launchd is asked within a look of it, not after the pause.
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        advance(agent, 6 + 15 + 60 + 300)
        XCTAssertEqual(host.kickstarts, 4)
        XCTAssertEqual(agent.jobStanding, .refused)
        var off = launchdsJob()
        off.switchedOff = true
        host.agentJob = off
        advance(agent, 65)
        XCTAssertEqual(agent.jobStanding, .switchedOff)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.enableAgentInLoginItems))
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.agentJobNotRunning))
        host.launchdRefuses = false
        host.agentJob = launchdsJob()
        advance(agent, 6)
        XCTAssertEqual(host.kickstarts, 5)
        XCTAssertTrue(agent.leftToJob, "the switch turned on again: asked at once")
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testTheWindowOpenedOrCheckAgainAsksLaunchdAtOnceAfterARefusal() {
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        advance(agent, 6 + 15 + 60)
        XCTAssertEqual(host.kickstarts, 3, "five minutes to the next try")
        advance(agent, 30)
        XCTAssertEqual(host.kickstarts, 3)
        // "Check Again": the next look comes at once, and asks launchd.
        agent.checkAgentJobAgain()
        advance(agent, 1)
        XCTAssertEqual(host.kickstarts, 4)
        XCTAssertEqual(agent.jobStanding, .refused, "refused again")
        advance(agent, 5)
        XCTAssertEqual(host.kickstarts, 4, "the pause starts over")
        // The window opened: the same.
        host.launchdRefuses = false
        agent.windowShown()
        advance(agent, 1)
        XCTAssertEqual(host.kickstarts, 5)
        XCTAssertTrue(agent.leftToJob)
    }

    // MARK: A job switched on that launchd has not loaded (0.4.1, U15.1 A)

    /// The job as the installer leaves it switched on, launchd not having loaded it (it would at the
    /// next login): with `launchctl bootstrap` it runs the agent.
    private func notLoadedJob(switchedOff: Bool? = false) -> AgentJob {
        var job = launchdsJob()
        job.loaded = false
        job.switchedOff = switchedOff
        return job
    }

    func testAJobSwitchedOnThatLaunchdHasNotLoadedIsLoadedOnceTheInstallerHadItsTimeAndThisCopyLeaves() {
        host.agentJob = notLoadedJob()
        host.windowOpen = true
        var atBootstrap: (heldLock: Bool, waiting: [CLICommand])?
        host.onBootstrap = { [unowned self] in atBootstrap = (self.store.holdsLock, self.waiting()) }
        let agent = service()
        advance(agent, 35)
        XCTAssertEqual(host.bootstraps, 0, "the installer and the uninstaller load and unload the job themselves: left to them for a while")
        XCTAssertEqual(agent.jobStanding, .handingOver)
        XCTAssertTrue(agent.snapshot.whatToDo.filter(jobAdvice.contains).isEmpty, "\(agent.snapshot.whatToDo)")
        advance(agent, 10)
        XCTAssertEqual(host.bootstraps, 1)
        XCTAssertEqual(host.kickstarts, 0, "launchd had nothing to kickstart")
        XCTAssertTrue(agent.leftToJob)
        // The order of `LaunchPolicy.leaveToJob`: the wish, the lock, then launchd.
        XCTAssertEqual(atBootstrap?.heldLock, false)
        XCTAssertEqual(atBootstrap?.waiting, [.showWindow(page: nil)])
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
        XCTAssertTrue(host.lines.contains("launchd's job was switched on but not loaded, and is loaded now: this process leaves, and asks it for its window"),
                      "\(host.lines)")
    }

    func testAJobThatLaunchdRefusesToLoadIsAskedAgainLaterAndAtOnceWhenTheWindowIsOpened() {
        host.agentJob = notLoadedJob()
        host.launchdRefusesToLoad = true
        let agent = service()
        advance(agent, 45)
        XCTAssertEqual(host.bootstraps, 1)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(store.holdsLock)
        XCTAssertEqual(agent.jobStanding, .refused)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.agentJobNotRunning))
        XCTAssertTrue(host.lines.contains("launchd did not load its job: this process stays the agent, and asks again in 10 s"), "\(host.lines)")
        advance(agent, 10)
        XCTAssertEqual(host.bootstraps, 2, "no new wait for the installer: the same job, seen so all along")
        advance(agent, 30)
        XCTAssertEqual(host.bootstraps, 2)
        host.launchdRefusesToLoad = false
        agent.windowShown()
        advance(agent, 1)
        XCTAssertEqual(host.bootstraps, 3)
        XCTAssertTrue(agent.leftToJob)
    }

    private func neverLoaded(switchedOff: Bool?) -> AgentService {
        host.agentJob = notLoadedJob(switchedOff: switchedOff)
        let agent = service()
        advance(agent, 300)
        agent.windowShown()
        agent.checkAgentJobAgain()
        advance(agent, 300)
        XCTAssertEqual(host.bootstraps, 0, "the user's switch is never overruled, nor guessed")
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertTrue(store.holdsLock)
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.agentJobNotRunning))
        return agent
    }

    func testAJobSwitchedOffIsNeverLoadedAndTheWindowAsksForTheSwitch() {
        let agent = neverLoaded(switchedOff: true)
        XCTAssertEqual(agent.jobStanding, .switchedOff)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.enableAgentInLoginItems))
    }

    func testAJobWhoseSwitchCannotBeReadIsNeverLoadedAndTheWindowSaysNothingOfIt() {
        let agent = neverLoaded(switchedOff: nil)
        XCTAssertEqual(agent.jobStanding, .unknown)
        XCTAssertTrue(agent.snapshot.whatToDo.filter(jobAdvice.contains).isEmpty, "\(agent.snapshot.whatToDo)")
    }

    func testAnInstallationWithoutTheJobsFileSaysToPutItBack() {
        host.agentJob = .notInstalled
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.jobStanding, .noJobFile)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.restoreAgentJob), "\(agent.snapshot.whatToDo)")
        XCTAssertTrue(host.lines.contains("launchd's job for the agent: noJobFile"), "\(host.lines)")
        XCTAssertFalse(host.lines.contains { $0.contains("launchd's job for the agent") && $0.contains("/") }, "a name, no path")
        // The installer puts it back: the advice goes, and this copy leaves.
        host.agentJob = launchdsJob()
        advance(agent, 66)
        XCTAssertTrue(agent.leftToJob)
    }

    // MARK: The job put back with one click (0.4.2)

    /// A job that is really missing as the macOS layer reads it: launchd does not have it, no file
    /// anywhere, and the listing of switches says nothing against it.
    private let missingJob = AgentJob(file: nil, loaded: false, switchedOff: false)

    func testAMissingJobIsPutBackWithOneClickAndOnlyThen() throws {
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.jobStanding, .noJobFile)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.restoreAgentJob))
        // Never without the click, however long it runs.
        advance(agent, 1_200)
        XCTAssertEqual(host.jobFileWrites.count, 0)
        XCTAssertEqual(host.pathBootstraps, [])
        XCTAssertEqual(host.bootstraps + host.kickstarts, 0)
        // The click: the file as the installer writes it, for this state directory, into the passwd
        // home; launchd loads it, and its agent comes.
        host.onJobFileWrite = { [unowned self] in self.host.agentJob.file = AgentJobFile(program: "/bin/sh", environment: ["ZC_HOME": self.home.path]) }
        host.onBootstrap = { [unowned self] in self.host.agentJob = self.launchdsJob() }
        let looks = host.jobLooks
        XCTAssertEqual(agent.restoreAgentJob(), .written(.loaded))
        let write = try XCTUnwrap(host.jobFileWrites.first)
        XCTAssertEqual(write.home, "/Users/someone")
        XCTAssertEqual(write.contents, AgentJobFile.render(program: "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak", zcHome: home.path))
        XCTAssertEqual(host.pathBootstraps, ["/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist"])
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: written, loaded"), "\(host.lines)")
        XCTAssertFalse(host.lines.contains { $0.hasPrefix("restoring") && $0.contains("/") }, "labels only, no path")
        // It is looked at again at once, and this copy leaves the agent to the job as any copy does.
        advance(agent, 1)
        XCTAssertGreaterThan(host.jobLooks, looks)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.restoreAgentJob))
        XCTAssertEqual(host.jobFileWrites.count, 1)
    }

    func testOnlyTheInstalledCopyPutsItBack() {
        host.agentJob = missingJob
        host.bundlePath = "/Users/someone/Downloads/ZoneCloak.app"
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.restoreAgentJob(), .refused(.notTheInstalledCopy))
        XCTAssertEqual(host.jobFileWrites.count, 0)
        XCTAssertEqual(host.pathBootstraps, [])
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: refused: notTheInstalledCopy"), "\(host.lines)")
    }

    func testAJobLaunchdHasIsNeitherMissingNorPutBack() {
        // launchd has the job and runs its agent, and no file of it was found where it was looked
        // for: 0.4.1 said "put it back" here.
        host.agentJob = AgentJob(file: nil, loaded: true, switchedOff: false, running: true)
        let agent = service()
        advance(agent, 10)
        XCTAssertNotEqual(agent.jobStanding, .noJobFile)
        XCTAssertTrue(agent.snapshot.whatToDo.filter(jobAdvice.contains).isEmpty, "\(agent.snapshot.whatToDo)")
        XCTAssertEqual(agent.restoreAgentJob(), .refused(.jobNotMissing))
        XCTAssertEqual(host.jobFileWrites.count, 0)
        XCTAssertFalse(agent.leftToJob, "no file to judge the job by: it stays as it was")
    }

    func testPutBackAndSwitchedOffTheWindowAsksForTheSwitch() {
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        // The file is back, and the job turns out to be switched off in Login Items: launchd does not load it.
        host.onJobFileWrite = { [unowned self] in
            var job = self.notLoadedJob(switchedOff: true)
            job.file = AgentJobFile(program: "/bin/sh", environment: ["ZC_HOME": self.home.path])
            self.host.agentJob = job
        }
        host.launchdRefusesToLoad = true
        XCTAssertEqual(agent.restoreAgentJob(), .written(.notLoaded))
        advance(agent, 2)
        XCTAssertEqual(agent.jobStanding, .switchedOff)
        XCTAssertTrue(agent.snapshot.whatToDo.contains(.enableAgentInLoginItems))
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.restoreAgentJob))
        XCTAssertFalse(agent.leftToJob)
    }

    func testASwitchThatCannotBeReadIsNotGuessedTheFileIsWrittenAndNotLoaded() {
        host.agentJob = AgentJob(file: nil, loaded: false, switchedOff: nil)
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.jobStanding, .noJobFile)
        XCTAssertEqual(agent.restoreAgentJob(), .written(.switchUnread))
        XCTAssertEqual(host.jobFileWrites.count, 1)
        XCTAssertEqual(host.pathBootstraps, [])
    }

    func testAFileThatCannotBeWrittenIsSaidAndNothingIsLoaded() {
        host.agentJob = missingJob
        host.jobFileWriteResult = .failure(.cannotWrite(errno: EACCES))
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.restoreAgentJob(), .notWritten(.cannotWrite(errno: EACCES)))
        XCTAssertEqual(host.pathBootstraps, [])
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: not written: errno \(EACCES)"), "\(host.lines)")
        XCTAssertEqual(agent.jobStanding, .noJobFile)
    }

    func testTheClickLooksAtLaunchdBeforeItWritesOverTheJob() {
        // Review (review/job-fix-tests): the job was missing at this copy's last look, which comes
        // once a minute while nothing changes. Since then the installer has run again: launchd has
        // the job, from the installer's file, and runs its agent. The click must not write this
        // copy's rendering over the installer's file (which differs when the installer was given a
        // ZC_HOME this copy does not have) on the strength of a look that no longer holds.
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.jobStanding, .noJobFile)
        host.agentJob = launchdsJob(running: true)
        XCTAssertEqual(agent.restoreAgentJob(), .refused(.jobNotMissing))
        XCTAssertEqual(host.jobFileWrites.count, 0)
        XCTAssertEqual(host.pathBootstraps, [])
    }

    // MARK: Review fixes of the one-click restore (0.4.2)

    func testAPasswdHomeThatIsTheRootDirectoryOrNoneIsNoHomeAndNothingIsWritten() {
        // The installer refuses a HOME of "/": the app neither looks there nor writes there.
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        for none in ["/", "//", "", nil] as [String?] {
            host.passwdHome = none
            XCTAssertEqual(agent.restoreAgentJob(), .notWritten(.noHome), String(describing: none))
        }
        XCTAssertEqual(host.jobFileWrites.count, 0)
        XCTAssertEqual(host.pathBootstraps, [])
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: not written: noHome"), "\(host.lines)")
    }

    func testTheJobCountsAsRestoredOnlyWhenLaunchdHasItAfterTheLoad() {
        // launchctl bootstrap says yes, and launchd does not have the job when it is asked right after.
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.restoreAgentJob(), .written(.notLoaded))
        XCTAssertEqual(host.pathBootstraps.count, 1)
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: written, launchd did not load it"), "\(host.lines)")
    }

    func testTheSwitchIsReadAtTheClickNotAtTheLastLook() {
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        XCTAssertEqual(agent.jobStanding, .noJobFile)
        // Switched off in Login Items since the last look; the job is still missing (no file).
        host.agentJob = AgentJob(file: nil, loaded: false, switchedOff: true)
        XCTAssertEqual(agent.restoreAgentJob(), .written(.switchedOff))
        XCTAssertEqual(host.jobFileWrites.count, 1)
        XCTAssertEqual(host.pathBootstraps, [], "the user's switch is never overruled")
        XCTAssertTrue(host.lines.contains("restoring launchd's job for the agent: written, not loaded: the job is switched off"),
                      "\(host.lines)")
    }

    func testOnlyACopyThatCanPutTheJobBackIsOfferedTheButton() {
        host.agentJob = missingJob
        let agent = service()
        advance(agent, 10)
        XCTAssertTrue(agent.agentJobRestorable)
        // A copy opened from elsewhere can never put it back: its click could only be refused.
        host.bundlePath = "/Users/someone/Downloads/ZoneCloak.app"
        XCTAssertFalse(agent.agentJobRestorable)
        host.bundlePath = "/Applications/ZoneCloak.app/"
        XCTAssertTrue(agent.agentJobRestorable)
    }

    func testTheJobFileWatchAlsoWatchesThePasswdHome() throws {
        // The installer writes the job's file into the passwd home, which need not be this process's.
        let passwd = home.appendingPathComponent("passwd home", isDirectory: true).path
        host.passwdHome = passwd
        let agent = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.4.2", language: .en,
                                 startedByLaunchd: false, seed: 3)
        XCTAssertNil(agent.jobFileStamp(), "no file in either home")
        let file = URL(fileURLWithPath: LaunchPolicy.jobFilePath(homeDirectory: passwd))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("job".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        XCTAssertEqual(agent.jobFileStamp() ?? 0, 1_700_000_000, accuracy: 1)
    }

    func testARefusalThatPassesDoesNotKeepThisCopyTheAgent() {
        // The installer took the job out of launchd between this copy's look and its kickstart,
        // and put it back: the refusal was of that moment (second review round).
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        advance(agent, 6)
        XCTAssertEqual(host.kickstarts, 1)
        XCTAssertFalse(agent.leftToJob)
        host.launchdRefuses = false
        advance(agent, 8)
        XCTAssertFalse(agent.leftToJob, "not before the pause is over")
        // Within the twenty seconds the installer waits for a copy from elsewhere to leave.
        advance(agent, 7)
        XCTAssertTrue(agent.leftToJob, "the next try, some seconds later")
        XCTAssertEqual(host.kickstarts, 2)
        XCTAssertFalse(store.holdsLock)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
        XCTAssertEqual(waiting(), [.showWindow(page: nil)], "one wish for the window, not one per try")
    }

    func testAJobThatKeepsNotRunningTheAgentIsAskedAboutOnceAMinute() {
        // An installed copy opened by hand next to a job that is switched off in Login Items: it
        // may run for days, and each look at the job runs launchctl twice (second review round).
        var job = launchdsJob()
        job.switchedOff = true
        host.agentJob = job
        host.windowOpen = true
        let agent = service()
        advance(agent, 60)
        XCTAssertGreaterThanOrEqual(host.jobLooks, 10, "eagerly at first: something may be about to change")
        let looks = host.jobLooks
        advance(agent, 600)
        XCTAssertGreaterThanOrEqual(host.jobLooks - looks, 9)
        XCTAssertLessThanOrEqual(host.jobLooks - looks, 11, "once a minute while the answer stays the same")
        // Whether its process runs is no other answer (launchd's agent comes and goes).
        job.running = true
        host.agentJob = job
        let slow = host.jobLooks
        advance(agent, 300)
        XCTAssertLessThanOrEqual(host.jobLooks - slow, 6)
        // Another answer that still does not run the agent: eagerly again, for a while.
        host.agentJob = AgentJob(file: job.file, loaded: false, switchedOff: nil)
        advance(agent, 60)
        let changed = host.jobLooks
        advance(agent, 30)
        XCTAssertGreaterThanOrEqual(host.jobLooks - changed, 5)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
    }

    func testTheInstallerWritingTheJobsFileAnewIsLookedAtAtOnce() {
        // The helper is installed, the job switched off, a copy opened from somewhere else has
        // run for a while. The installer runs again: the helper's pin file stays where it was, so
        // nothing "appears", and the installer waits some twenty seconds for this copy to leave.
        var job = launchdsJob()
        job.switchedOff = true
        host.agentJob = job
        jobFileWritten = 1_000
        host.windowOpen = true
        let agent = service()
        advance(agent, 310)
        let looks = host.jobLooks
        advance(agent, 20)
        XCTAssertEqual(host.jobLooks, looks, "the looks have slowed down")
        // It writes the job's file, then switches the job on and loads it.
        jobFileWritten = 2_000
        advance(agent, 5)
        XCTAssertEqual(host.jobLooks, looks + 1, "looked at with the next look for the helper")
        XCTAssertFalse(agent.leftToJob)
        host.agentJob = launchdsJob()
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob, "within one look of the job running the agent")
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testTheHelperAppearingIsLookedAtAtOnceHoweverSlowTheLooksHadBecome() {
        var job = launchdsJob()
        job.switchedOff = true
        host.agentJob = job
        let agent = service()
        advance(agent, 300)
        // The installer runs again: the helper goes and comes back, and the job with it.
        uninstall()
        advance(agent, 10)
        let looks = host.jobLooks
        advance(agent, 20)
        XCTAssertEqual(host.jobLooks, looks, "without the helper no job is looked for")
        installHelper()
        advance(agent, 5)
        XCTAssertTrue(agent.helperIsInstalled)
        XCTAssertEqual(host.jobLooks, looks + 1, "with the look that found the helper, not a minute later")
        // The job follows some seconds later: this copy leaves within one look of it.
        advance(agent, 15)
        host.agentJob = launchdsJob()
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
    }

    func testAJobLaunchdRefusesWhileAnotherAgentTakesTheDirectoryEndsThisCopy() throws {
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        // launchd says no to the kickstart, yet its agent (started by KeepAlive in that moment)
        // takes the state directory: a live app of another pid in the lock's note.
        let other = Store(home: home)
        host.onKickstart = { [unowned self] in
            XCTAssertTrue(other.acquireLock())
            try? Data("app 1\n".utf8).write(to: self.store.lockURL)
        }
        advance(agent, 6)
        other.releaseLock()
        XCTAssertTrue(agent.leftToJob)
        XCTAssertFalse(store.holdsLock)
        XCTAssertEqual(host.leftToJob.count, 1)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
        XCTAssertEqual(waiting(), [.showWindow(page: nil)], "the wish stays for the agent that has the directory")
        XCTAssertTrue(host.lines.contains("launchd did not start its job, and the state directory went to another agent: this process leaves"))
    }

    func testWhileItHoldsTheAppsItselfItStays() {
        // The helper is installed and silent: this copy holds the protected apps stopped itself.
        // Leaving now would hand them to an agent that starts with nothing held.
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        host.windowOpen = true
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertTrue(agent.snapshot.agentFreezes)
        XCTAssertEqual(agent.state.ownFreeze.records.map(\.pid), [400])
        host.agentJob = launchdsJob()
        let looks = host.jobLooks
        advance(agent, 60)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertEqual(host.signals.filter { !$0.stop }.count, 0, "nothing was let go")
        // 0.4.1 (U15.1 A): it still looks, and the window says nothing of Login Items: the job runs
        // the agent once this copy has let go of the apps.
        XCTAssertGreaterThan(host.jobLooks, looks)
        XCTAssertEqual(agent.jobStanding, .handingOver)
        XCTAssertTrue(agent.snapshot.whatToDo.filter(jobAdvice.contains).isEmpty, "\(agent.snapshot.whatToDo)")
        // The helper answers again and holds the apps: now this copy leaves.
        host.helperAnswers = true
        advance(agent, 12)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 1)
    }

    // MARK: What keeps it from leaving in the middle of something (second review round)

    private func outbox() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: store.outboxURL.path)) ?? [] }

    func testAnAnswerOwedKeepsItUntilGiven() throws {
        // The command line waits for an environment check that is on its way.
        host.windowOpen = true
        let agent = service()
        advance(agent, 6)
        let id = UUID().uuidString
        try store.submit(CLIRequest(id: id, createdAt: host.wall, command: .environment(json: false)))
        agent.pollInbox()
        host.agentJob = launchdsJob()
        advance(agent, 12)
        XCTAssertFalse(agent.leftToJob, "it owes the environment check's answer")
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertTrue(store.holdsLock)
        advance(agent, 30)
        XCTAssertTrue(outbox().contains { $0.lowercased().contains(id.lowercased()) }, "the answer (it took too long) was written: \(outbox())")
        XCTAssertTrue(agent.leftToJob, "and then it leaves")
    }

    func testACommandBeingAnsweredKeepsItUntilItsAnswerIsWritten() throws {
        // A command whose handling steps the agent, at the moment a look at the job is due: the
        // job runs the agent, and the command's answer is not written yet. On a Mac the process
        // ends inside `leaveToJob`, and the command line would wait for nothing.
        host.windowOpen = true
        host.testHooks = true
        let agent = service()
        advance(agent, 6)
        host.agentJob = launchdsJob()
        host.mono += 5.5
        try store.submit(CLIRequest(id: UUID().uuidString, createdAt: host.wall, command: .debugSession(ending: false)))
        agent.pollInbox()
        XCTAssertEqual(waiting(), [], "the command was taken and answered")
        XCTAssertFalse(agent.leftToJob, "not while the inbox is being answered")
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertEqual(host.leftToJob.count, 0)
        XCTAssertTrue(store.holdsLock)
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob, "at the next look")
    }

    func testAQuittingAgentDoesNotLeave() {
        let agent = service()
        advance(agent, 6)
        agent.beginQuit(handover: false) {}
        XCTAssertEqual(host.terminated, 1)
        // Whatever still wakes it before the process has ended.
        host.agentJob = launchdsJob()
        advance(agent, 12)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertEqual(host.leftToJob.count, 0)
        XCTAssertTrue(store.holdsLock)
    }

    /// An installed copy opened by hand, with its window open, before its job runs the agent.
    private func copyOpenedByHand() -> AgentService {
        host.windowOpen = true
        let agent = service()
        advance(agent, 6)
        return agent
    }

    /// The job runs the agent now, while something the window started is on its way: this copy
    /// stays until that has its answer, and leaves at the next look, not from inside the answer.
    private func assertItStaysUntilAnswered(_ agent: AgentService, _ what: String, answered: () -> Bool, line: UInt = #line) {
        host.agentJob = launchdsJob()
        advance(agent, 12)
        XCTAssertFalse(agent.leftToJob, what, line: line)
        XCTAssertEqual(host.kickstarts, 0, what, line: line)
        XCTAssertTrue(store.holdsLock, what, line: line)
        XCTAssertFalse(answered(), what, line: line)
        host.answerHeld()
        XCTAssertTrue(answered(), what, line: line)
        XCTAssertFalse(agent.leftToJob, "\(what): not from inside the answer", line: line)
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob, "\(what): at the next look", line: line)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true, what, line: line)
    }

    func testAnAdministratorsPromptOnTheScreenKeepsItUntilAnswered() {
        let agent = copyOpenedByHand()
        host.holdAdmin = true
        var reply: HelperReply??
        agent.admin(.setEnabled(false)) { reply = $0 }
        assertItStaysUntilAnswered(agent, "the administrator's prompt would go with the process", answered: { reply != nil })
        XCTAssertEqual(reply, .some(.accepted))
    }

    func testAppsThatWereQuitAndAreNotOpenAgainKeepItUntilTheyAre() {
        let agent = copyOpenedByHand()
        host.holdRelaunch = true
        var done: Bool?
        agent.relaunch(["com.google.Chrome"]) { done = $0 }
        assertItStaysUntilAnswered(agent, "the apps would stay quit", answered: { done != nil })
        XCTAssertEqual(host.relaunched, [["com.google.Chrome"]])
    }

    func testASelfTestOnItsWayKeepsItUntilItsResult() {
        let agent = copyOpenedByHand()
        host.holdSelfTest = true
        var results: [Bool] = []
        agent.runSelfTest { results.append($0) }
        // Asked for again while it runs: answered "no" at once, and counted for nothing.
        agent.runSelfTest { results.append($0) }
        XCTAssertEqual(results, [false])
        assertItStaysUntilAnswered(agent, "the window waits for the result", answered: { results.count == 2 })
        XCTAssertEqual(results, [false, true])
    }

    func testAnAnswerThatComesTwiceDoesNotHideTheNextOperation() {
        // A host that answers one request twice: the count of what is on its way does not go
        // below nothing, where the next operation would bring it back to "nothing on its way".
        let agent = copyOpenedByHand()
        host.adminAnswers = 2
        var replies = 0
        agent.admin(.setEnabled(false)) { _ in replies += 1 }
        XCTAssertEqual(replies, 2)
        host.holdRelaunch = true
        var done: Bool?
        agent.relaunch(["com.google.Chrome"]) { done = $0 }
        assertItStaysUntilAnswered(agent, "the apps would stay quit", answered: { done != nil })
    }

    // MARK: A look for the helper that failed (second review round)

    /// The helper is installed and silent: this copy holds the protected app stopped itself.
    private func holdingTheAppsItself() -> AgentService {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertTrue(agent.snapshot.agentFreezes)
        XCTAssertEqual(agent.state.ownFreeze.records.map(\.pid), [400])
        return agent
    }

    private var continued: [[Int32]] { host.signals.filter { !$0.stop }.map(\.pids) }
    private let lookFailed = "whether the system helper is installed could not be read: ZoneCloak goes by what it knew"

    func testALookForTheHelperThatFailedLetsNothingGo() {
        let agent = holdingTheAppsItself()
        // No descriptor left, an interrupted call, a disk error: the pin file is where it was.
        host.helperLook = .unknown
        let looks = host.helperLooks
        let before = changes
        advance(agent, 60)
        XCTAssertGreaterThanOrEqual(host.helperLooks - looks, 10)
        XCTAssertTrue(agent.helperIsInstalled, "it keeps what it knew")
        XCTAssertEqual(agent.snapshot.helperInstalled, true)
        XCTAssertTrue(agent.snapshot.agentFreezes)
        XCTAssertEqual(continued, [], "the protected app stays stopped")
        XCTAssertEqual(agent.state.ownFreeze.records.map(\.pid), [400])
        XCTAssertEqual(host.lines.filter { $0 == lookFailed }.count, 1, "said once, not at every look: \(host.lines)")
        XCTAssertFalse(host.lines.contains { $0.contains("not installed") })
        XCTAssertEqual(changes, before, "nothing the window shows has changed")
        // A look that works again, and says the same as before: nothing to do.
        host.helperLook = nil
        advance(agent, 10)
        XCTAssertEqual(continued, [])
        // Another failure is worth its line again.
        host.helperLook = .unknown
        advance(agent, 10)
        XCTAssertEqual(host.lines.filter { $0 == lookFailed }.count, 2)
        // The pin file is gone for real: now what this copy stopped goes on.
        host.helperLook = .notInstalled
        advance(agent, 6)
        XCTAssertFalse(agent.helperIsInstalled)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertEqual(continued, [[400]])
        XCTAssertEqual(agent.state.ownFreeze.records, [])
    }

    func testAFirstLookThatFailedIsNotTakenAsNotInstalled() throws {
        // An earlier run ended while it held the protected app stopped: its record is on disk.
        _ = holdingTheAppsItself()
        try leave02Behind()
        host.userCities = [storedCity: Data([1])]
        host.helperLook = .unknown
        let jobLooks = host.jobLooks
        let agent = service()
        XCTAssertNil(agent.snapshot.helperInstalled, "not known is not \"not installed\"")
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.install))
        XCTAssertTrue(host.lines.contains("whether the system helper is installed could not be read: not known until it can"), "\(host.lines)")
        advance(agent, 60)
        XCTAssertNil(agent.snapshot.helperInstalled)
        XCTAssertEqual(continued, [], "what the earlier run stopped stays stopped")
        XCTAssertEqual(agent.state.ownFreeze.records.map(\.pid), [400])
        // Until it is known to be installed, nothing of the user's is changed either.
        XCTAssertTrue(exists("config.json"))
        XCTAssertEqual(host.userCities, [storedCity: Data([1])])
        XCTAssertEqual(host.jobLooks, jobLooks, "and launchd's job is not looked for")
        XCTAssertFalse(host.lines.contains { $0.contains("not installed") })
        // The first look that works: installed, and what waited for that is done.
        host.helperLook = nil
        let before = changes
        advance(agent, 6)
        XCTAssertEqual(agent.snapshot.helperInstalled, true)
        XCTAssertGreaterThan(changes, before)
        XCTAssertFalse(exists("config.json"))
        XCTAssertEqual(host.userCities, [:])
        XCTAssertEqual(continued, [])
    }

    func testAFirstLookThatFailedAndThenFindsNoHelperSaysSoThen() {
        _ = holdingTheAppsItself()
        host.helperLook = .unknown
        let agent = service()
        advance(agent, 12)
        XCTAssertEqual(continued, [])
        host.helperLook = .notInstalled
        advance(agent, 6)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertEqual(agent.snapshot.whatToDo, [.install])
        XCTAssertEqual(continued, [[400]], "what the earlier run stopped goes on, as at a start that finds no helper")
        XCTAssertTrue(host.lines.contains("the system helper is not installed: nothing of 0.2 is moved and no fix is made until it is"))
    }

    // MARK: What a read of the pin file says (second review round)

    func testOnlyAMissingOrUntrustedPinFileSaysNotInstalled() {
        let pin = String(repeating: "0a", count: 20)
        XCTAssertEqual(HelperPinRead.text(pin + "\n").installation, .installed)
        XCTAssertEqual(HelperPinRead.text(pin + "\n").requirement, "cdhash H\"\(pin)\"")
        // No file, no directory to hold it, a link where the file should be (never followed).
        for code in [ENOENT, ENOTDIR, ELOOP] {
            XCTAssertEqual(HelperPinRead.openFailed(errno: code).installation, .notInstalled, "\(code)")
        }
        XCTAssertEqual(HelperPinRead.untrusted.installation, .notInstalled)
        XCTAssertEqual(HelperPinRead.text("").installation, .notInstalled)
        XCTAssertEqual(HelperPinRead.text("not a pin").installation, .notInstalled)
        // The look's own failures say nothing about the helper.
        for code in [EMFILE, ENFILE, EINTR, EIO, EACCES, EPERM, ENOMEM, EAGAIN, 0, -1] {
            XCTAssertEqual(HelperPinRead.openFailed(errno: code).installation, .unknown, "\(code)")
        }
        XCTAssertEqual(HelperPinRead.unreadable.installation, .unknown)
    }

    func testInstalledIsWhatTheConnectionAccepts() {
        // One test for both (review INSTALL-3): installed exactly when there is a pin to require.
        let reads: [HelperPinRead] = [.text(String(repeating: "f", count: 40)), .text(String(repeating: "F", count: 40) + " \n"),
                                      .text(String(repeating: "f", count: 39)), .text(""), .untrusted, .unreadable,
                                      .openFailed(errno: ENOENT), .openFailed(errno: EMFILE)]
        for read in reads {
            XCTAssertEqual(read.installation == .installed, read.requirement != nil, "\(read)")
        }
    }
}

// MARK: Adversarial review of 0.4.1 A (launchd's job as measured)

extension AgentInstallationTests {
    /// A job switched on that launchd keeps refusing to load: the tries pause 60 s, 5 min, 15 min,
    /// and the looks in between come at the slow pace (once a minute), as next to a job switched
    /// off. Each look runs launchctl twice, and this copy may run like this for days.
    func testAJobLaunchdKeepsRefusingToLoadIsLookedAtAboutOnceAMinuteBetweenTries() {
        host.agentJob = notLoadedJob()
        host.launchdRefusesToLoad = true
        let agent = service()
        advance(agent, 45)
        XCTAssertEqual(host.bootstraps, 1)
        advance(agent, 120)
        let looks = host.jobLooks
        let tries = host.bootstraps
        advance(agent, 1_200)
        let triesSince = host.bootstraps - tries
        XCTAssertLessThanOrEqual(triesSince, 3, "60 s, 5 min, 15 min")
        XCTAssertLessThanOrEqual(host.jobLooks - looks, 20 + 2 * triesSince + 2,
                                 "20 minutes: about once a minute, plus a look at the end of each pause")
        XCTAssertFalse(agent.leftToJob)
    }

    /// Holding the apps it stopped itself (the helper silent), next to a job switched on that
    /// launchd has not loaded: it may not leave, possibly for hours, and the answer does not
    /// change. The looks slow down to once a minute, as for a loaded job in the same case.
    func testWhileItHoldsTheAppsNextToAJobNotLoadedItLooksAboutOnceAMinute() {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        host.windowOpen = true
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertTrue(agent.snapshot.agentFreezes)
        host.agentJob = notLoadedJob()
        advance(agent, 120)
        XCTAssertEqual(agent.jobStanding, .handingOver)
        let looks = host.jobLooks
        advance(agent, 600)
        XCTAssertLessThanOrEqual(host.jobLooks - looks, 11, "once a minute while the answer stays the same")
        XCTAssertEqual(host.bootstraps, 0)
        XCTAssertFalse(agent.leftToJob)
    }

    /// The plan's check (U15.2 step 3, z3_login_item_again): switched on again in Login Items
    /// without launchd loading it, the lock goes to launchd's agent within 90 seconds. The job's
    /// file was written long ago (no installer at work), and this copy has run next to the job
    /// switched off for a while, so its looks have slowed down.
    func testAJobSwitchedOnAgainLongAfterItsFileWasWrittenIsLoadedWithin90Seconds() {
        var off = notLoadedJob(switchedOff: true)
        off.loaded = false
        host.agentJob = off
        jobFileWritten = 1_000
        let agent = service()
        advance(agent, 300)
        // Right after a look (the unlucky moment).
        let looks = host.jobLooks
        var waited = 0.0
        while host.jobLooks == looks, waited < 120 {
            advance(agent, 1)
            waited += 1
        }
        host.agentJob = notLoadedJob()
        advance(agent, 90)
        XCTAssertEqual(host.bootstraps, 1, "loaded within 90 s of the switch")
        XCTAssertTrue(agent.leftToJob)
    }

    /// The window coming to the front after launchd refused: nothing changed, so the window keeps
    /// saying the job does not run while the job is asked again; it does not drop the advice
    /// (and log a hand-over) only to show it again a moment later.
    func testTheWindowComingToTheFrontAfterARefusalDoesNotClaimAHandOver() {
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob()
        host.launchdRefuses = true
        advance(agent, 6 + 15 + 60)
        XCTAssertEqual(agent.jobStanding, .refused)
        var standings: [LaunchPolicy.JobStanding] = []
        agent.onChange = { standings.append(agent.jobStanding) }
        let lines = host.lines.count
        agent.windowShown()
        advance(agent, 6)
        XCTAssertFalse(standings.contains(.handingOver), "\(standings)")
        XCTAssertFalse(host.lines[lines...].contains("launchd's job for the agent: handingOver"), "\(host.lines[lines...])")
        XCTAssertEqual(agent.jobStanding, .refused)
    }
}
