import XCTest
@testable import ZCCore

/// Whether a start of the app brings the window up, and what a start does that finds the app running.
final class LaunchPolicyTests: XCTestCase {
    private let grace = 120.0

    private func facts(forCommand: Bool = false, marked: Bool = false, sinceLogin: Double? = 3600,
                       registered: Bool = false, crashed: Bool = false) -> LaunchFacts {
        LaunchFacts(startedForCommand: forCommand, markedAsLoginItemStart: marked, secondsSinceLogin: sinceLogin,
                    loginItemRegistered: registered, lastWindowOpenCrashed: crashed)
    }

    private func shows(_ facts: LaunchFacts) -> Bool {
        LaunchPolicy.windowAtLaunch(facts, loginGrace: grace).show
    }

    func testAStartByAPersonShowsTheWindow() {
        XCTAssertTrue(shows(facts()))
        XCTAssertTrue(shows(facts(registered: true)), "long after the login, the login item has nothing to do with it")
        XCTAssertTrue(shows(facts(sinceLogin: 5)), "soon after the login, with no login item registered: a person")
        XCTAssertTrue(shows(facts(sinceLogin: nil, registered: true)), "when the login is not known the window comes")
    }

    func testAStartForACommandShowsNothing() {
        XCTAssertFalse(shows(facts(forCommand: true)))
        XCTAssertFalse(shows(facts(forCommand: true, sinceLogin: nil, registered: true)))
    }

    func testAStartByTheLoginItemShowsNothing() {
        XCTAssertFalse(shows(facts(marked: true)), "the system said so")
        XCTAssertFalse(shows(facts(marked: true, sinceLogin: nil)))
        XCTAssertFalse(shows(facts(sinceLogin: 0, registered: true)))
        XCTAssertFalse(shows(facts(sinceLogin: 30, registered: true)))
        XCTAssertFalse(shows(facts(sinceLogin: grace, registered: true)), "the bound is part of the allowance, as in the engine")
        XCTAssertTrue(shows(facts(sinceLogin: grace + 0.5, registered: true)))
    }

    func testALoginThatSeemsToLieAheadIsNotKnown() {
        // A clock that was set back, or agents that were all started again: nothing can be read
        // from it, and a window too many is the smaller mistake.
        XCTAssertTrue(shows(facts(sinceLogin: -1, registered: true)))
        XCTAssertTrue(shows(facts(sinceLogin: -.infinity, registered: true)))
        XCTAssertTrue(shows(facts(sinceLogin: .nan, registered: true)))
    }

    func testAfterAWindowThatDidNotComeUpTheNextStartLeavesItAlone() {
        XCTAssertFalse(shows(facts(crashed: true)))
        XCTAssertFalse(shows(facts(sinceLogin: nil, crashed: true)))
    }

    func testEveryDecisionSaysWhy() {
        var seen = Set<String>()
        for forCommand in [false, true] {
            for marked in [false, true] {
                for since in [nil, 5.0, 5000.0] as [Double?] {
                    for registered in [false, true] {
                        for crashed in [false, true] {
                            let decision = LaunchPolicy.windowAtLaunch(
                                facts(forCommand: forCommand, marked: marked, sinceLogin: since, registered: registered, crashed: crashed),
                                loginGrace: grace)
                            XCTAssertFalse(decision.why.isEmpty)
                            seen.insert(decision.why)
                            // Whatever else is known, these three never show a window by themselves.
                            if forCommand || marked || crashed { XCTAssertFalse(decision.show, decision.why) }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(seen.count, 5, "one reason per rule: \(seen.sorted())")
    }

    // MARK: A start that finds the app running

    private func second(_ origin: Store.StartOrigin, _ outcome: Store.StartOutcome, _ facts: LaunchFacts) -> LaunchPolicy.SecondStart {
        LaunchPolicy.secondStart(origin: origin, outcome: outcome, facts, loginGrace: grace)
    }

    func testASecondStartByAPersonAsksTheRunningAppForItsWindow() {
        XCTAssertEqual(second(.plain, .appAlreadyRuns(pid: 77), facts()), .askRunningAppForWindow(pid: 77))
        XCTAssertEqual(second(.plain, .appAlreadyRuns(pid: 77), facts(crashed: true)), .askRunningAppForWindow(pid: 77),
                       "the mark is about a start that opens a window by itself; here a person asks")
    }

    func testEveryOtherSecondStartJustLeaves() {
        XCTAssertEqual(second(.commandLine, .appAlreadyRuns(pid: 77), facts(forCommand: true)), .leave)
        XCTAssertEqual(second(.commandLine, .appAlreadyRuns(pid: 77), facts()), .leave, "the origin decides, whatever the facts say")
        XCTAssertEqual(second(.plain, .appAlreadyRuns(pid: 77), facts(forCommand: true)), .leave)
        XCTAssertEqual(second(.plain, .appAlreadyRuns(pid: 77), facts(marked: true)), .leave)
        XCTAssertEqual(second(.plain, .appAlreadyRuns(pid: 77), facts(sinceLogin: 10, registered: true)), .leave,
                       "the system restoring the app at login, next to the login item")
        XCTAssertEqual(second(.plain, .lockBusy, facts()), .leave)
        XCTAssertEqual(second(.plain, .nothingToAnswer, facts()), .leave)
        XCTAssertEqual(second(.commandLine, .nothingToAnswer, facts(forCommand: true)), .leave)
    }

    func testAProcessThatRunsIsNotASecondStart() {
        XCTAssertEqual(second(.plain, .run, facts()), .leave, "asked about the wrong case, it does nothing")
    }

    // MARK: launchd's job for the agent (field review INST-3, RT-2)

    private let homeDirectory = "/Users/someone"
    private let program = "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak"
    private var usualState: URL { Store.defaultHome(environment: [:], homeDirectory: homeDirectory) }

    /// The job's file as scripts/install.sh.in writes it, line for line.
    private func installersFile(program: String? = nil, stateDirectory: String? = nil, label: String = "dev.lumen.agent") -> Data {
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<plist version=\"1.0\">", "<dict>",
                     "\t<key>Label</key>", "\t<string>\(label)</string>",
                     "\t<key>ProgramArguments</key>", "\t<array>", "\t\t<string>\(program ?? self.program)</string>", "\t</array>",
                     "\t<key>EnvironmentVariables</key>", "\t<dict>", "\t\t<key>ZC_STARTED_BY</key><string>launchd</string>"]
        if let directory = stateDirectory { lines.append("\t\t<key>ZC_HOME</key><string>\(directory)</string>") }
        lines += ["\t</dict>", "\t<key>RunAtLoad</key>", "\t<true/>", "\t<key>KeepAlive</key>", "\t<true/>",
                  "\t<key>LimitLoadToSessionType</key>", "\t<string>Aqua</string>",
                  "\t<key>ProcessType</key>", "\t<string>Interactive</string>", "</dict>", "</plist>"]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func runs(_ job: AgentJob, in state: URL? = nil, programThere: Bool = true) -> Bool {
        let installed = program
        return LaunchPolicy.jobRunsTheAgent(job, stateHome: state ?? usualState, homeDirectory: homeDirectory,
                                            isExecutable: { programThere && $0 == installed })
    }

    func testTheJobsFileIsReadAsTheInstallerWritesIt() throws {
        let plain = try XCTUnwrap(AgentJobFile(plist: installersFile()))
        XCTAssertEqual(plain, AgentJobFile(program: program, environment: ["ZC_STARTED_BY": "launchd"]))
        let elsewhere = try XCTUnwrap(AgentJobFile(plist: installersFile(stateDirectory: "/tmp/zc home")))
        XCTAssertEqual(elsewhere.environment["ZC_HOME"], "/tmp/zc home")
        XCTAssertNil(AgentJobFile(plist: installersFile(label: "dev.lumen.other")), "another job's file")
        XCTAssertNil(AgentJobFile(plist: installersFile(program: "zonecloak")), "a program launchd would have to look for")
        XCTAssertNil(AgentJobFile(plist: Data("not a property list".utf8)))
        XCTAssertNil(AgentJobFile(plist: Data()))
        let both = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>Label</key><string>dev.lumen.agent</string>
            <key>Program</key><string>/opt/zc/zonecloak</string>
            <key>ProgramArguments</key><array><string>\(program)</string></array></dict></plist>
            """.utf8)
        XCTAssertEqual(AgentJobFile(plist: both)?.program, "/opt/zc/zonecloak", "launchd runs Program when there is one")
    }

    func testASwitchedOffJobIsReadAsTheInstallerReadsIt() {
        func listing(_ lines: String...) -> String { "disabled services = {\n" + lines.map { "\t\($0)\n" }.joined() + "}\n" }
        let label = HelperNames.agentLabel
        XCTAssertTrue(LaunchPolicy.isSwitchedOff(listing: listing("\"com.apple.Siri.agent\" => enabled", "\"dev.lumen.agent\" => disabled"),
                                                 label: label))
        XCTAssertTrue(LaunchPolicy.isSwitchedOff(listing: listing("\"dev.lumen.agent\" => true"), label: label), "as systems before 15 list it")
        XCTAssertFalse(LaunchPolicy.isSwitchedOff(listing: listing("\"dev.lumen.agent\" => enabled"), label: label))
        XCTAssertFalse(LaunchPolicy.isSwitchedOff(listing: listing("\"dev.lumen.agent\" => false"), label: label))
        XCTAssertFalse(LaunchPolicy.isSwitchedOff(listing: listing("\"dev.lumen.agent.x\" => disabled", "\"x.dev.lumen.agent\" => disabled"),
                                                  label: label), "other jobs")
        XCTAssertFalse(LaunchPolicy.isSwitchedOff(listing: listing(), label: label))
    }

    func testTheJobRunsTheAgentOnlyWhenLaunchdHasItSwitchedOnWithItsProgramInPlace() {
        let file = AgentJobFile(program: program, environment: ["ZC_STARTED_BY": "launchd"])
        XCTAssertTrue(runs(AgentJob(file: file, loaded: true, switchedOff: false)))
        XCTAssertFalse(runs(AgentJob(file: file, loaded: false, switchedOff: false)), "launchd does not have it")
        XCTAssertFalse(runs(AgentJob(file: file, loaded: true, switchedOff: true)), "switched off: launchd starts nothing")
        XCTAssertFalse(runs(AgentJob(file: file, loaded: true, switchedOff: nil)), "whether it is switched off could not be read")
        XCTAssertFalse(runs(AgentJob(file: nil, loaded: true, switchedOff: false)), "no file of the installer's")
        XCTAssertFalse(runs(AgentJob(file: file, loaded: true, switchedOff: false), programThere: false),
                       "the app was moved away: the job cannot start it")
        XCTAssertFalse(runs(.notInstalled))
    }

    func testTheJobRunsTheAgentOfItsOwnStateDirectoryOnly() {
        let elsewhere = AgentJob(file: AgentJobFile(program: program, environment: ["ZC_HOME": "/tmp/zc home"]), loaded: true, switchedOff: false)
        XCTAssertTrue(runs(elsewhere, in: URL(fileURLWithPath: "/tmp/zc home", isDirectory: true)))
        XCTAssertTrue(runs(elsewhere, in: URL(fileURLWithPath: "/tmp/zc home/", isDirectory: true)), "whatever slashes end it")
        XCTAssertFalse(runs(elsewhere), "a command line with the usual state directory: the job's agent would never see its request")
        let usual = AgentJob(file: AgentJobFile(program: program), loaded: true, switchedOff: false)
        XCTAssertTrue(runs(usual))
        XCTAssertFalse(runs(usual, in: URL(fileURLWithPath: "/tmp/zc home", isDirectory: true)))
        // A relative ZC_HOME counts for nothing, in the job as in the app.
        let relative = AgentJob(file: AgentJobFile(program: program, environment: ["ZC_HOME": "zc"]), loaded: true, switchedOff: false)
        XCTAssertTrue(runs(relative))
    }

    private func first(_ origin: Store.StartOrigin, _ facts: LaunchFacts, byLaunchd: Bool = false, jobRuns: Bool) -> LaunchPolicy.FirstStart {
        LaunchPolicy.firstStart(startedByLaunchd: byLaunchd, origin: origin, facts, jobRunsTheAgent: jobRuns, loginGrace: grace)
    }

    func testLaunchdsOwnStartIsTheAgent() {
        for jobRuns in [false, true] {
            XCTAssertEqual(first(.plain, facts(), byLaunchd: true, jobRuns: jobRuns), .runAsAgent)
        }
    }

    func testAStartOutsideLaunchdIsTheAgentWhileNoJobRunsOne() {
        XCTAssertEqual(first(.plain, facts(), jobRuns: false), .runAsAgent)
        XCTAssertEqual(first(.commandLine, facts(forCommand: true), jobRuns: false), .runAsAgent)
    }

    func testAStartOutsideLaunchdLeavesTheAgentToTheJob() {
        // Opened by a person: the job's agent is asked for its window, as the agent that runs is
        // asked by a second start.
        XCTAssertEqual(first(.plain, facts(), jobRuns: true), .leaveToJob(askForWindow: true))
        XCTAssertEqual(first(.plain, facts(crashed: true), jobRuns: true), .leaveToJob(askForWindow: true),
                       "the mark is about a start that opens a window by itself; here a person asks")
        // Started for a command: the command waits in the inbox, and asks for no window.
        XCTAssertEqual(first(.commandLine, facts(forCommand: true), jobRuns: true), .leaveToJob(askForWindow: false))
        XCTAssertEqual(first(.commandLine, facts(), jobRuns: true), .leaveToJob(askForWindow: false), "the origin decides")
        XCTAssertEqual(first(.plain, facts(forCommand: true), jobRuns: true), .leaveToJob(askForWindow: false))
        // Started at login (0.2's login item, say): no window, as at any start at login.
        XCTAssertEqual(first(.plain, facts(marked: true), jobRuns: true), .leaveToJob(askForWindow: false))
        XCTAssertEqual(first(.plain, facts(sinceLogin: 10, registered: true), jobRuns: true), .leaveToJob(askForWindow: false))
    }

    // MARK: Whether the job's process runs (review INSTALL-7)

    /// `launchctl print gui/<uid>/dev.lumen.agent`, as far as it matters here.
    private func printed(state: String?, inner: String? = nil) -> String {
        var lines = ["gui/501/dev.lumen.agent = {", "\tactive count = 1",
                     "\tpath = /Users/someone/Library/LaunchAgents/dev.lumen.agent.plist", "\ttype = LaunchAgent"]
        if let state = state { lines.append("\tstate = \(state)") }
        lines += ["", "\tprogram = \(program)", "\targuments = {", "\t\t\(program)", "\t}", "",
                  "\tdomain = gui/501 [100003]", "\tminimum runtime = 10", "\truns = 3", "\tpid = 4242"]
        if let inner = inner { lines += ["\tendpoints = {", "\t\t\"dev.lumen.agent.x\" = {", "\t\t\tstate = \(inner)", "\t\t}", "\t}"] }
        lines += ["\tproperties = keepalive | runatload", "}"]
        return lines.joined(separator: "\n") + "\n"
    }

    func testAJobsListingSaysWhetherItsProcessRuns() {
        XCTAssertTrue(LaunchPolicy.isRunning(printed: printed(state: "running")))
        for state in ["not running", "spawn scheduled", "waiting", "exited", "running (throttled)", ""] {
            XCTAssertFalse(LaunchPolicy.isRunning(printed: printed(state: state)), state)
        }
        XCTAssertFalse(LaunchPolicy.isRunning(printed: printed(state: nil)), "no state line: not known to run")
        XCTAssertFalse(LaunchPolicy.isRunning(printed: printed(state: "not running", inner: "running")),
                       "the job's own line counts, not one of something it holds")
        XCTAssertTrue(LaunchPolicy.isRunning(printed: printed(state: "running", inner: "inactive")))
        XCTAssertFalse(LaunchPolicy.isRunning(printed: ""))
        XCTAssertFalse(LaunchPolicy.isRunning(printed: "Could not find service \"dev.lumen.agent\" in domain for port\n"))
        XCTAssertTrue(LaunchPolicy.isRunning(printed: printed(state: "running").replacingOccurrences(of: "\n", with: "\r\n")))
    }

    func testAJobThatRunsIsNotStartedAndOneThatDoesNotIsKickstarted() {
        let file = AgentJobFile(program: program)
        var kickstarts = 0
        XCTAssertFalse(AgentJob(file: file, loaded: true, switchedOff: false).running, "not known to run unless the listing said so")
        XCTAssertFalse(AgentJob.notInstalled.running)
        XCTAssertTrue(LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: true, switchedOff: false, running: true)) {
            kickstarts += 1
            return false
        })
        XCTAssertEqual(kickstarts, 0, "launchd is asked nothing about a job that runs")
        for taken in [true, false] {
            kickstarts = 0
            XCTAssertEqual(LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: true, switchedOff: false, running: false)) {
                kickstarts += 1
                return taken
            }, taken)
            XCTAssertEqual(kickstarts, 1)
        }
    }

    // MARK: An agent that launchd did not start, while it runs (review WINDOW-4)

    private func running(byLaunchd: Bool = false, helper: Bool = true, jobRuns: Bool = true, holds: Bool = false, owes: Bool = false,
                         window: Bool = false) -> LaunchPolicy.FirstStart {
        LaunchPolicy.whileRunning(startedByLaunchd: byLaunchd, helperInstalled: helper, jobRunsTheAgent: jobRuns, holdsAppsItself: holds,
                                  owesAnswers: owes, windowIsOpen: window)
    }

    func testAnAgentOutsideLaunchdLeavesOnceTheJobRunsTheAgent() {
        XCTAssertEqual(running(), .leaveToJob(askForWindow: false))
        XCTAssertEqual(running(window: true), .leaveToJob(askForWindow: true), "its open window is asked of the job's agent")
    }

    func testItNeverLeavesWhileTheJobDoesNotRunTheAgent() {
        for window in [false, true] {
            XCTAssertEqual(running(jobRuns: false, window: window), .runAsAgent)
            XCTAssertEqual(running(byLaunchd: true, window: window), .runAsAgent, "launchd's own agent is the job's")
            XCTAssertEqual(running(helper: false, window: window), .runAsAgent, "without the helper it changes nothing")
            XCTAssertEqual(running(holds: true, window: window), .runAsAgent, "the apps it holds stopped stay held")
            XCTAssertEqual(running(owes: true, window: window), .runAsAgent, "an answer it owes is given first")
        }
    }

    // MARK: Leaving the agent to the job (review INSTALL-1)

    private var stateHome: URL!
    private var store: Store!
    private var clock: Timestamp = 1_800_000_000

    override func setUpWithError() throws {
        stateHome = FileManager.default.temporaryDirectory.appendingPathComponent("zc-launch-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: stateHome)
        try store.prepare()
        clock = 1_800_000_000
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: stateHome)
    }

    private let wishID = "00000000-0000-0000-0000-00000000000A"
    private var job: AgentJob { AgentJob(file: AgentJobFile(program: program), loaded: true, switchedOff: false) }

    /// Leaves as process 500 does that holds the state directory; `launchd` is what the kickstart does and says.
    private func leave(askForWindow: Bool = true, origin: Store.StartOrigin = .plain, job: AgentJob? = nil,
                       alive: Set<Int32> = [], launchd: () -> Bool) -> LaunchPolicy.Leaving {
        XCTAssertEqual(store.beginAppStart(origin: .plain, now: { self.clock }, pid: 500), .run)
        return LaunchPolicy.leaveToJob(store: store, job: job ?? self.job, askForWindow: askForWindow, origin: origin, kickstart: launchd,
                                       now: { self.clock }, makeID: { self.wishID }, pid: 500, isAlive: { alive.contains($0) },
                                       sleep: { self.clock += $0 })
    }

    func testTheLockIsLetGoAndTheWishIsInBeforeLaunchdIsAsked() {
        var seen: (held: Bool, locked: Bool, wish: Bool)?
        let other = Store(home: stateHome)
        let leaving = leave {
            seen = (self.store.holdsLock, other.isLocked(), self.store.hasRequest(id: self.wishID))
            return true
        }
        XCTAssertEqual(leaving, .left(askedForWindow: true))
        XCTAssertEqual(seen?.held, false)
        XCTAssertEqual(seen?.locked, false, "launchd's agent finds the state directory free the moment it is started")
        XCTAssertEqual(seen?.wish, true)
        XCTAssertFalse(store.holdsLock)
        XCTAssertTrue(store.hasRequest(id: wishID), "the wish waits for the job's agent")
        XCTAssertEqual(store.takeRequests(now: clock).requests.map(\.command), [.showWindow(page: nil)])
    }

    func testNoWindowIsAskedForUnlessWished() {
        XCTAssertEqual(leave(askForWindow: false) { true }, .left(askedForWindow: false))
        XCTAssertEqual(store.takeRequests(now: clock).requests.count, 0)
        XCTAssertFalse(store.holdsLock)
    }

    func testAJobThatRunsAlreadyIsLeftToWithoutAKickstart() {
        var kickstarts = 0
        var running = job
        running.running = true
        XCTAssertEqual(leave(job: running) {
            kickstarts += 1
            return false
        }, .left(askedForWindow: true))
        XCTAssertEqual(kickstarts, 0)
        XCTAssertFalse(store.holdsLock)
    }

    func testWhenLaunchdRefusesTheProcessTakesTheDirectoryAgainAndIsTheAgent() {
        XCTAssertEqual(leave { false }, .stays)
        XCTAssertTrue(store.holdsLock)
        XCTAssertEqual(store.lockHolder()?.pid, 500)
        XCTAssertFalse(store.hasRequest(id: wishID), "its own window comes as at any start: the wish is taken back")
    }

    func testWhenLaunchdRefusesAndAnAgentCameUpMeanwhileTheStartFindsItRunning() {
        // launchd's agent (process 600) took the directory between the release and the refusal:
        // this start is a second start now, and its wish is still there for that agent.
        let other = Store(home: stateHome)
        let leaving = leave(alive: [600]) {
            XCTAssertEqual(other.beginAppStart(origin: .plain, now: { self.clock }, pid: 600), .run)
            return false
        }
        XCTAssertEqual(leaving, .lost(.appAlreadyRuns(pid: 600), askedForWindow: true))
        XCTAssertFalse(store.holdsLock)
        XCTAssertTrue(store.hasRequest(id: wishID))
        other.releaseLock()
    }

    func testWhenLaunchdRefusesAStartForACommandThatWasAnsweredMeanwhileLeaves() throws {
        // The command line started this process for its request; another agent answered it in
        // the moment the directory was free, and is gone again.
        let request = CLIRequest(id: "00000000-0000-0000-0000-00000000000B", createdAt: clock, command: .status(json: false))
        try store.submit(request)
        let leaving = leave(askForWindow: false, origin: .commandLine) {
            self.store.withdraw(id: request.id)
            return false
        }
        XCTAssertEqual(leaving, .lost(.nothingToAnswer, askedForWindow: false))
        XCTAssertFalse(store.holdsLock)
    }

    // MARK: The agent that took over (review INSTALL-2)

    func testTheAgentThatTookTheDirectoryIsFoundByTheLocksNote() {
        _ = leave(askForWindow: false) { true }
        var naps = 0
        let other = Store(home: stateHome)
        // launchd's agent (process 600) takes the directory after three looks.
        let found = LaunchPolicy.agentThatTookOver(store: store, from: 500, waitingUpTo: 5, isAlive: { $0 == 600 }, sleep: { _ in
            naps += 1
            if naps == 3 { XCTAssertEqual(other.beginAppStart(origin: .plain, now: { self.clock }, pid: 600), .run) }
        })
        XCTAssertEqual(found, 600)
        XCTAssertEqual(naps, 3)
        other.releaseLock()
    }

    func testAnAgentThatDoesNotComeInTimeIsNotWaitedForLonger() {
        _ = leave(askForWindow: false) { true }
        var waited = 0.0
        // The note still names this process, which wrote it last.
        XCTAssertEqual(store.lockHolder()?.pid, 500)
        XCTAssertNil(LaunchPolicy.agentThatTookOver(store: store, from: 500, waitingUpTo: 5, isAlive: { _ in true }, sleep: { waited += $0 }))
        XCTAssertEqual(waited, 5, accuracy: 0.01)
        XCTAssertEqual(LaunchPolicy.takeOverWait, 5)
    }

    func testOnlyALiveAppCountsAsTheAgentThatTookOver() throws {
        _ = leave(askForWindow: false) { true }
        func found(_ note: String, alive: Bool = true) throws -> Int32? {
            try Data(note.utf8).write(to: store.lockURL)
            return LaunchPolicy.agentThatTookOver(store: store, from: 500, waitingUpTo: 0.3, isAlive: { _ in alive }, sleep: { _ in })
        }
        XCTAssertEqual(try found("app 600\n"), 600)
        XCTAssertNil(try found("app 600\n", alive: false), "an agent that is gone again")
        XCTAssertNil(try found("restore 600\n"), "a command line that restores is no agent")
        XCTAssertNil(try found("app 500\n"), "this process's own note")
        XCTAssertNil(try found("nonsense\n"))
    }
}
