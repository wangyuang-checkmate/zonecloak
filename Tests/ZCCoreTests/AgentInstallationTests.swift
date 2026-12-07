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

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-install-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
        changes = 0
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

    func testAJobWhoseAgentRunsAlreadyIsNotStartedAgain() {
        // launchd started the job's agent when the installer loaded it (RunAtLoad): it is on its
        // way to the state directory, and launchd is asked nothing (review INSTALL-7).
        let agent = copyFromTheDownload()
        installHelper()
        host.agentJob = launchdsJob(running: true)
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertFalse(store.holdsLock)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testAJobThatDoesNotRunTheAgentChangesNothing() {
        let file = launchdsJob().file
        let jobs: [(AgentJob, String)] = [
            (.notInstalled, "no job"),
            (AgentJob(file: file, loaded: false, switchedOff: false), "launchd does not have it"),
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
            advance(agent, 60)
            XCTAssertGreaterThanOrEqual(host.jobLooks, looks + 10, why)
            XCTAssertFalse(agent.leftToJob, why)
            XCTAssertTrue(store.holdsLock, why)
            XCTAssertGreaterThan(host.sent.count, sent, "\(why): it goes on as the agent")
        }
        XCTAssertEqual(host.kickstarts, 0)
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
    }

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
        host.agentJob = launchdsJob(running: true)
        advance(agent, 6)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.leftToJob.first?.askedForWindow, true)
    }

    func testAJobLaunchdRefusesToStartLeavesThisCopyTheAgent() {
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
        XCTAssertTrue(host.lines.contains("launchd did not start its job: this process stays the agent"))
        // It goes on as the agent, and does not ask launchd again in this run.
        let sent = host.sent.count
        let looks = host.jobLooks
        advance(agent, 120)
        XCTAssertGreaterThan(host.sent.count, sent)
        XCTAssertEqual(host.kickstarts, 1)
        XCTAssertEqual(host.jobLooks, looks)
        XCTAssertTrue(store.holdsLock)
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
        advance(agent, 60)
        XCTAssertFalse(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 0)
        XCTAssertEqual(host.signals.filter { !$0.stop }.count, 0, "nothing was let go")
        // The helper answers again and holds the apps: now this copy leaves.
        host.helperAnswers = true
        advance(agent, 12)
        XCTAssertTrue(agent.leftToJob)
        XCTAssertEqual(host.kickstarts, 1)
    }
}
