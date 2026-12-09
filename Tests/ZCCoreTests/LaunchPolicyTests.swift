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
        XCTAssertTrue(LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: true, switchedOff: false, running: true), kickstart: {
            kickstarts += 1
            return false
        }, bootstrap: { XCTFail("a loaded job is never loaded again"); return false }))
        XCTAssertEqual(kickstarts, 0, "launchd is asked nothing about a job that runs")
        for taken in [true, false] {
            kickstarts = 0
            XCTAssertEqual(LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: true, switchedOff: false, running: false), kickstart: {
                kickstarts += 1
                return taken
            }, bootstrap: { XCTFail("a loaded job is never loaded again"); return false }), taken)
            XCTAssertEqual(kickstarts, 1)
        }
    }

    // MARK: A job switched on that launchd has not loaded (0.4.1, U15.1 A)

    func testAJobSwitchedOnThatLaunchdHasNotLoadedIsLoadedAndNeverSwitchedOn() {
        let file = AgentJobFile(program: program)
        for taken in [true, false] {
            var bootstraps = 0
            XCTAssertEqual(LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: false, switchedOff: false), kickstart: {
                XCTFail("launchd does not have it to kickstart")
                return false
            }, bootstrap: {
                bootstraps += 1
                return taken
            }), taken)
            XCTAssertEqual(bootstraps, 1)
        }
    }

    func testAJobSwitchedOffOrWhoseSwitchCannotBeReadIsNeverLoaded() {
        let file = AgentJobFile(program: program)
        for switchedOff in [true, nil] as [Bool?] {
            for loaded in [false, true] {
                let job = AgentJob(file: file, loaded: loaded, switchedOff: switchedOff)
                XCTAssertFalse(LaunchPolicy.jobCanRunTheAgent(job, stateHome: usualState, homeDirectory: homeDirectory,
                                                               isExecutable: { _ in true }), "\(String(describing: switchedOff))")
            }
            _ = LaunchPolicy.jobStartsTheAgent(AgentJob(file: file, loaded: false, switchedOff: switchedOff), kickstart: {
                XCTFail("not loaded")
                return true
            }, bootstrap: {
                XCTFail("the user's switch is never overruled, nor guessed: \(String(describing: switchedOff))")
                return true
            })
        }
        _ = LaunchPolicy.jobStartsTheAgent(.notInstalled, kickstart: { XCTFail("no job"); return true },
                                           bootstrap: { XCTFail("no job file"); return true })
    }

    func testAJobSwitchedOnCanRunTheAgentOnceLoaded() {
        let notLoaded = AgentJob(file: AgentJobFile(program: program), loaded: false, switchedOff: false)
        XCTAssertTrue(LaunchPolicy.jobCanRunTheAgent(notLoaded, stateHome: usualState, homeDirectory: homeDirectory, isExecutable: { _ in true }))
        XCTAssertFalse(LaunchPolicy.jobRunsTheAgent(notLoaded, stateHome: usualState, homeDirectory: homeDirectory, isExecutable: { _ in true }),
                       "not before it is loaded")
        XCTAssertFalse(LaunchPolicy.jobCanRunTheAgent(notLoaded, stateHome: usualState, homeDirectory: homeDirectory, isExecutable: { _ in false }))
    }

    // MARK: Where the job stands (0.4.1, U15.1 A)

    private func reading(file: Bool = true, executable: Bool = true, same: Bool = true, loaded: Bool = true,
                         off: Bool? = false) -> LaunchPolicy.JobReading {
        LaunchPolicy.JobReading(fileValid: file, programExecutable: executable, sameStateDirectory: same, loaded: loaded, switchedOff: off)
    }

    private func standing(byLaunchd: Bool = false, _ reading: LaunchPolicy.JobReading?, waits: Bool = false, handsOver: Bool = true,
                          refused: Bool = false) -> LaunchPolicy.JobStanding {
        LaunchPolicy.jobStanding(startedByLaunchd: byLaunchd, reading: reading, waitsForItself: waits, mayHandOver: handsOver, refused: refused)
    }

    func testLaunchdsOwnAgentIsTheJobWhateverItReads() {
        for reading in [nil, reading(), reading(file: false), reading(off: true), reading(loaded: false)] as [LaunchPolicy.JobReading?] {
            XCTAssertEqual(standing(byLaunchd: true, reading, refused: true), .isTheJob)
        }
    }

    func testTheJobsStandingGoesByWhatWasMeasured() {
        XCTAssertEqual(standing(nil), .unknown, "not looked at yet")
        // 0.4.2: missing only when launchd does not have the job either.
        XCTAssertEqual(standing(reading(file: false, loaded: false)), .noJobFile)
        XCTAssertEqual(standing(reading(file: false, loaded: false, off: true)), .noJobFile, "the file first: switching on would not help")
        XCTAssertEqual(standing(reading(executable: false, loaded: false)), .noJobFile, "the app was moved away")
        XCTAssertEqual(standing(reading(file: false, executable: false, same: false, loaded: false, off: nil)), .noJobFile,
                       "nothing at all, as `AgentJob.notInstalled` reads")
        // launchd has the job: not missing, whatever was found of its file (0.4.1 said it was).
        XCTAssertEqual(standing(reading(file: false)), .unknown, "its file was not found: nothing said")
        XCTAssertEqual(standing(reading(file: false, off: true)), .unknown)
        XCTAssertEqual(standing(reading(executable: false)), .unknown, "its program is launchd's matter")
        XCTAssertEqual(standing(reading(file: false), refused: true), .unknown)
        XCTAssertEqual(standing(reading(same: false)), .unknown, "a job for another state directory: nothing said")
        XCTAssertEqual(standing(reading(off: nil)), .unknown, "a switch that could not be read is not taken for off")
        XCTAssertEqual(standing(reading(off: true)), .switchedOff)
        XCTAssertEqual(standing(reading(loaded: false, off: true)), .switchedOff)
        XCTAssertEqual(standing(reading(off: true), refused: true), .switchedOff, "the switch, not the refusal, is what to change")
        XCTAssertEqual(standing(reading(), refused: true), .refused)
        XCTAssertEqual(standing(reading(loaded: false), refused: true), .refused)
        XCTAssertEqual(standing(reading()), .handingOver)
        XCTAssertEqual(standing(reading(), handsOver: false), .handingOver, "loaded and switched on: the job runs the agent")
        XCTAssertEqual(standing(reading(loaded: false)), .handingOver, "loaded by this process, once settled")
        XCTAssertEqual(standing(reading(loaded: false), waits: true, handsOver: false), .handingOver, "once it has let go of the apps")
        XCTAssertEqual(standing(reading(loaded: false), handsOver: false), .notLoaded)
    }

    func testAReadingIsTakenFromTheJobAsLaunchdAndTheFileHaveIt() {
        let elsewhere = AgentJob(file: AgentJobFile(program: program, environment: ["ZC_HOME": "/tmp/zc home"]), loaded: true, switchedOff: false)
        let read = LaunchPolicy.JobReading(elsewhere, stateHome: usualState, homeDirectory: homeDirectory, isExecutable: { _ in true })
        XCTAssertEqual(read, reading(same: false))
        let gone = LaunchPolicy.JobReading(AgentJob(file: AgentJobFile(program: program), loaded: false, switchedOff: nil, running: true),
                                           stateHome: usualState, homeDirectory: homeDirectory, isExecutable: { _ in false })
        XCTAssertEqual(gone, LaunchPolicy.JobReading(fileValid: true, programExecutable: false, sameStateDirectory: true, loaded: false,
                                                     switchedOff: nil, running: true))
        XCTAssertEqual(LaunchPolicy.JobReading(.notInstalled, stateHome: usualState, homeDirectory: homeDirectory),
                       reading(file: false, executable: false, same: false, loaded: false, off: nil))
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
                                       bootstrap: { XCTFail("a loaded job is never loaded again"); return false },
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

    // MARK: A job seen running by the agent that held the directory (second review round)

    /// Leaves as an agent does that ran as process 500 and held the state directory while the job
    /// was read; `during` is what the Mac does while it waits, with the time waited so far.
    private func leaveWhileRunning(job: AgentJob, alive: Set<Int32> = [], during: @escaping (Double) -> Void = { _ in },
                                   launchd: () -> Bool) -> (leaving: LaunchPolicy.Leaving, waited: Double) {
        XCTAssertEqual(store.beginAppStart(origin: .plain, now: { self.clock }, pid: 500), .run)
        var waited = 0.0
        let leaving = LaunchPolicy.leaveToJob(store: store, job: job, askForWindow: true, origin: .plain, heldAtTheRead: true,
                                              kickstart: launchd, bootstrap: { XCTFail("a loaded job is never loaded again"); return false },
                                              now: { self.clock }, makeID: { self.wishID }, pid: 500,
                                              isAlive: { alive.contains($0) }, sleep: {
            waited += $0
            self.clock += $0
            during(waited)
        })
        return (leaving, waited)
    }

    private var runningJob: AgentJob {
        var running = job
        running.running = true
        return running
    }

    func testAJobSeenRunningFromTheHeldDirectoryIsKickstartedWhenNobodyTakesIt() {
        // The process seen was launchd's agent on its way out, having found the directory held.
        var seen: (waited: Double, held: Bool, locked: Bool, wish: Bool)?
        var waitedSoFar = 0.0
        let other = Store(home: stateHome)
        let left = leaveWhileRunning(job: runningJob, during: { waitedSoFar = $0 }, launchd: {
            seen = (waitedSoFar, self.store.holdsLock, other.isLocked(), self.store.hasRequest(id: self.wishID))
            return true
        })
        XCTAssertEqual(left.leaving, .left(askedForWindow: true))
        XCTAssertEqual(seen?.waited ?? 0, LaunchPolicy.bounceWait, accuracy: 0.01, "the bouncing agent had its time to take the directory")
        XCTAssertEqual(seen?.held, false)
        XCTAssertEqual(seen?.locked, false, "the directory was free all the while")
        XCTAssertEqual(seen?.wish, true)
        XCTAssertEqual(LaunchPolicy.bounceWait, 2)
        XCTAssertFalse(store.holdsLock)
    }

    func testAJobSeenRunningFromTheHeldDirectoryThatTakesItIsAskedNothing() {
        // The process seen was launchd's agent before its last look at the lock: it takes the
        // directory this agent let go of (process 600), and launchd is asked nothing (review INSTALL-7).
        var kickstarts = 0
        let other = Store(home: stateHome)
        let left = leaveWhileRunning(job: runningJob, alive: [600], during: { waited in
            if waited >= 0.3, !other.holdsLock { XCTAssertEqual(other.beginAppStart(origin: .plain, now: { self.clock }, pid: 600), .run) }
        }, launchd: {
            kickstarts += 1
            return true
        })
        XCTAssertEqual(left.leaving, .left(askedForWindow: true))
        XCTAssertEqual(kickstarts, 0)
        XCTAssertEqual(left.waited, 0.3, accuracy: 0.01, "not waited for longer than it takes")
        XCTAssertTrue(store.hasRequest(id: wishID))
        other.releaseLock()
    }

    func testAJobSeenRunningFromTheHeldDirectoryThatLaunchdThenRefusesLeavesTheProcessTheAgent() {
        let stayed = leaveWhileRunning(job: runningJob, launchd: { false })
        XCTAssertEqual(stayed.leaving, .stays)
        XCTAssertTrue(store.holdsLock)
        XCTAssertFalse(store.hasRequest(id: wishID))
    }

    func testAJobNotSeenRunningIsKickstartedAtOnceAlsoFromTheHeldDirectory() {
        var kickstarts = 0
        let left = leaveWhileRunning(job: job, launchd: {
            kickstarts += 1
            return true
        })
        XCTAssertEqual(left.leaving, .left(askedForWindow: true))
        XCTAssertEqual(kickstarts, 1)
        XCTAssertEqual(left.waited, 0, "nothing to wait for")
    }

    // MARK: How often the job is looked at (second review round)

    private func jobThatDoesNotRunTheAgent() -> AgentJob { AgentJob(file: AgentJobFile(program: program), loaded: true, switchedOff: true) }

    func testLooksAtAJobThatKeepsNotRunningTheAgentSlowDown() {
        var looks = LaunchPolicy.JobLooks()
        XCTAssertTrue(looks.due(at: 0), "the first look comes at once")
        var time = 0.0
        // A minute's worth at the pace of the looks for the helper.
        for look in 1..<LaunchPolicy.JobLooks.eagerLooks {
            time += 5
            looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: time)
            XCTAssertTrue(looks.due(at: time), "look \(look)")
        }
        time += 5
        looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: time)
        XCTAssertFalse(looks.due(at: time + 5))
        XCTAssertFalse(looks.due(at: time + 59.9))
        XCTAssertTrue(looks.due(at: time + 60))
        // And stay slow while the answer stays the same, whether or not the job's process runs.
        var running = jobThatDoesNotRunTheAgent()
        running.running = true
        looks.found(running, canTakeOver: false, waiting: false, at: time + 60)
        XCTAssertFalse(looks.due(at: time + 119))
        XCTAssertTrue(looks.due(at: time + 120))
        XCTAssertEqual(LaunchPolicy.JobLooks.eagerLooks, 12)
        XCTAssertEqual(LaunchPolicy.JobLooks.slowInterval, 60)
    }

    private func slowedDown(at time: Double = 100) -> LaunchPolicy.JobLooks {
        var looks = LaunchPolicy.JobLooks()
        for _ in 0..<LaunchPolicy.JobLooks.eagerLooks { looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: time) }
        XCTAssertFalse(looks.due(at: time + 30))
        return looks
    }

    func testAnotherAnswerTheHelperOrAJobThatRunsTheAgentMakeTheLooksEagerAgain() {
        // Another answer that still does not run the agent (the installer at work: the file, then the job).
        var looks = slowedDown()
        looks.found(AgentJob(file: AgentJobFile(program: program), loaded: false, switchedOff: nil), canTakeOver: false, waiting: false, at: 160)
        XCTAssertTrue(looks.due(at: 160))
        // The helper found installed: at once.
        looks = slowedDown()
        looks.helperAppeared()
        XCTAssertTrue(looks.due(at: 100))
        looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: 100)
        XCTAssertTrue(looks.due(at: 100), "and eagerly again, counted from there")
        // A job that runs the agent, which this agent cannot be left to yet (it owes an answer):
        // with every look for the helper until it can.
        looks = slowedDown()
        XCTAssertFalse(looks.due(at: 101))
        for look in 0..<50 {
            // Inside the slow minute, where no look would be due otherwise.
            looks.found(job, canTakeOver: true, waiting: false, at: 100 + Double(look) * 0.01)
            XCTAssertTrue(looks.due(at: 101))
        }
        // And one that does not run the agent after it counts from one again.
        for _ in 0..<(LaunchPolicy.JobLooks.eagerLooks - 1) {
            looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: 101)
            XCTAssertTrue(looks.due(at: 101))
        }
        looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: 101)
        XCTAssertFalse(looks.due(at: 102))
    }

    func testTheJobsFileWrittenAnewMakesTheLooksEagerAgain() {
        // The first sight of the file tells nothing new.
        var looks = slowedDown()
        looks.note(fileStamp: 1_000)
        XCTAssertFalse(looks.due(at: 130))
        looks.note(fileStamp: 1_000)
        XCTAssertFalse(looks.due(at: 130), "the same file")
        // Written anew (the installer), gone (the uninstaller), there again.
        for stamp in [2_000, nil, 3_000] as [Double?] {
            looks = slowedDown()
            looks.note(fileStamp: 1_000)
            looks.note(fileStamp: stamp)
            XCTAssertTrue(looks.due(at: 130), "\(String(describing: stamp))")
            looks.found(jobThatDoesNotRunTheAgent(), canTakeOver: false, waiting: false, at: 130)
            XCTAssertTrue(looks.due(at: 130), "eagerly again")
        }
        // No file, and still none.
        looks = slowedDown()
        looks.note(fileStamp: nil)
        looks.note(fileStamp: nil)
        XCTAssertFalse(looks.due(at: 130))
        // 0.4.1: a pause after a refusal does not stay, as what launchd refused was another file.
        looks = LaunchPolicy.JobLooks()
        looks.note(fileStamp: 1_000)
        looks.found(job, canTakeOver: true, waiting: false, at: 100)
        looks.refused(at: 100)
        XCTAssertFalse(looks.mayStart(at: 105))
        looks.note(fileStamp: 2_000)
        XCTAssertTrue(looks.due(at: 105))
        XCTAssertTrue(looks.mayStart(at: 105))
        XCTAssertEqual(looks.refusals, 0)
    }

    // MARK: A job switched on and not loaded (review of 0.4.1 A)

    private func notLoaded(switchedOff: Bool? = false) -> AgentJob {
        AgentJob(file: job.file, loaded: false, switchedOff: switchedOff)
    }

    func testTheEndOfTheSettleIsLookedAtOnceNotAtEveryLookFromThenOn() {
        var looks = LaunchPolicy.JobLooks()
        // While this agent waits for itself, the same answer slows the looks down.
        for look in 0..<LaunchPolicy.JobLooks.eagerLooks {
            looks.found(notLoaded(), canTakeOver: true, waiting: true, at: Double(look))
        }
        XCTAssertFalse(looks.due(at: 20))
        XCTAssertTrue(looks.due(at: LaunchPolicy.JobLooks.loadSettle), "a look when the settle ends")
        looks.found(notLoaded(), canTakeOver: true, waiting: true, at: LaunchPolicy.JobLooks.loadSettle)
        XCTAssertTrue(looks.loadSettled(at: LaunchPolicy.JobLooks.loadSettle))
        XCTAssertFalse(looks.due(at: LaunchPolicy.JobLooks.loadSettle + 5), "then at the slow pace")
        XCTAssertFalse(looks.due(at: LaunchPolicy.JobLooks.loadSettle + 59))
        XCTAssertTrue(looks.due(at: LaunchPolicy.JobLooks.loadSettle + 60))
    }

    func testAJobTheUserSwitchedOnIsNotLeftToAnInstallerUnlessItsFileWasWrittenJustNow() {
        // Its file written long ago: no installer at work, loaded at the look that sees the switch on.
        var looks = LaunchPolicy.JobLooks()
        looks.note(fileStamp: 1_000, wall: 1_800_000_000)
        looks.found(notLoaded(switchedOff: true), canTakeOver: false, waiting: false, at: 100)
        looks.note(fileStamp: 1_000, wall: 1_800_000_060)
        looks.found(notLoaded(), canTakeOver: true, waiting: false, at: 160)
        XCTAssertTrue(looks.loadSettled(at: 160))
        // Written seconds ago (the installer writes it, then switches the job on and loads it).
        looks = LaunchPolicy.JobLooks()
        looks.note(fileStamp: 1_799_999_990, wall: 1_800_000_000)
        looks.found(notLoaded(switchedOff: true), canTakeOver: false, waiting: false, at: 100)
        looks.note(fileStamp: 1_799_999_990, wall: 1_800_000_005)
        looks.found(notLoaded(), canTakeOver: true, waiting: false, at: 105)
        XCTAssertFalse(looks.loadSettled(at: 105))
        XCTAssertTrue(looks.loadSettled(at: 105 + LaunchPolicy.JobLooks.loadSettle))
        // Not seen switched off before (seen first as on and not loaded, or after the uninstaller
        // took it out of launchd): the settle as before, however old the file.
        looks = LaunchPolicy.JobLooks()
        looks.note(fileStamp: 1_000, wall: 1_800_000_000)
        looks.found(AgentJob(file: job.file, loaded: true, switchedOff: false), canTakeOver: true, waiting: false, at: 100)
        looks.found(notLoaded(), canTakeOver: true, waiting: false, at: 105)
        XCTAssertFalse(looks.loadSettled(at: 105))
        // Without the wall clock the file is never taken for old.
        looks = LaunchPolicy.JobLooks()
        looks.note(fileStamp: 1_000)
        looks.found(notLoaded(switchedOff: true), canTakeOver: false, waiting: false, at: 100)
        looks.found(notLoaded(), canTakeOver: true, waiting: false, at: 105)
        XCTAssertFalse(looks.loadSettled(at: 105))
    }

    func testARefusalStandsUntilLaunchdAnswersTheLookMadeNow() {
        var looks = LaunchPolicy.JobLooks()
        looks.found(job, canTakeOver: true, waiting: false, at: 100)
        looks.refused(at: 100)
        XCTAssertTrue(looks.standsRefused)
        looks.lookNow()
        XCTAssertTrue(looks.mayStart(at: 101), "launchd is asked at once")
        XCTAssertTrue(looks.standsRefused, "and the job stands refused until it answers")
        looks.found(job, canTakeOver: true, waiting: false, at: 101)
        XCTAssertFalse(looks.standsRefused)
        // Without a refusal before, a look now claims none.
        looks = LaunchPolicy.JobLooks()
        looks.lookNow()
        XCTAssertFalse(looks.standsRefused)
    }

    func testTheJobsFileIsStampedByWhenItWasWritten() throws {
        let home = stateHome.appendingPathComponent("home", isDirectory: true)
        XCTAssertEqual(LaunchPolicy.jobFilePath(homeDirectory: "/Users/someone"), "/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist")
        XCTAssertNil(LaunchPolicy.jobFileStamp(homeDirectory: home.path), "no file")
        let file = URL(fileURLWithPath: LaunchPolicy.jobFilePath(homeDirectory: home.path))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        XCTAssertEqual(LaunchPolicy.jobFileStamp(homeDirectory: home.path) ?? 0, 1_700_000_000, accuracy: 1)
        // As the installer replaces it: a new file moved over the old one.
        let new = file.deletingLastPathComponent().appendingPathComponent(".new")
        try Data("two".utf8).write(to: new)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_100)], ofItemAtPath: new.path)
        XCTAssertEqual(rename(new.path, file.path), 0)
        XCTAssertEqual(LaunchPolicy.jobFileStamp(homeDirectory: home.path) ?? 0, 1_700_000_100, accuracy: 1)
    }

    func testARefusedStartIsAskedAgainLaterEachTimeUpToFifteenMinutesAndNeverGivenUp() {
        // 0.4.1 (U15.1 A): up to 0.4.0, four refusals left the job alone for the rest of the run,
        // and the window kept asking for a login item that had been switched on since.
        var looks = LaunchPolicy.JobLooks()
        var time = 10.0
        for (refusal, pause) in [10.0, 60, 300, 900, 900, 900, 900].enumerated() {
            looks.found(job, canTakeOver: true, waiting: false, at: time)
            XCTAssertTrue(looks.mayStart(at: time), "refusal \(refusal + 1)")
            looks.refused(at: time)
            XCTAssertEqual(looks.currentPause, pause, "refusal \(refusal + 1)")
            XCTAssertFalse(looks.mayStart(at: time + pause - 1), "refusal \(refusal + 1)")
            // The helper found again meanwhile does not shorten the pause.
            looks.helperAppeared()
            XCTAssertFalse(looks.mayStart(at: time + pause - 1), "refusal \(refusal + 1)")
            time += pause
            XCTAssertTrue(looks.due(at: time), "refusal \(refusal + 1): looked at when the pause is over")
            XCTAssertTrue(looks.mayStart(at: time), "refusal \(refusal + 1)")
        }
        XCTAssertEqual(looks.refusals, 7)
        XCTAssertEqual(LaunchPolicy.JobLooks.retryPauses, [10, 60, 300, 900])
    }

    func testLooksGoOnAtTheirPaceWhileLaunchdIsNotAskedAfterARefusal() {
        var looks = LaunchPolicy.JobLooks()
        looks.found(job, canTakeOver: true, waiting: false, at: 0)
        looks.refused(at: 0)
        looks.refused(at: 0)
        looks.refused(at: 0)
        // Five minutes before launchd is asked again. The job is still looked at, eagerly at first
        // and then once a minute, so that the window says what is true.
        var looked = 0
        var time = 0.0
        while time < 295 {
            time += 5
            if looks.due(at: time) {
                looked += 1
                looks.found(job, canTakeOver: true, waiting: false, at: time)
                XCTAssertFalse(looks.mayStart(at: time), "at \(time)")
            }
        }
        XCTAssertGreaterThanOrEqual(looked, LaunchPolicy.JobLooks.eagerLooks)
        XCTAssertLessThanOrEqual(looked, LaunchPolicy.JobLooks.eagerLooks + 5)
        XCTAssertTrue(looks.due(at: 300))
        XCTAssertTrue(looks.mayStart(at: 300))
    }

    func testAnotherAnswerFromLaunchdForgetsTheRefusals() {
        var looks = LaunchPolicy.JobLooks()
        looks.found(job, canTakeOver: true, waiting: false, at: 0)
        for _ in 0..<4 { looks.refused(at: 0) }
        XCTAssertFalse(looks.mayStart(at: 100))
        // The same answer, whether or not the job's process runs: the pause stays.
        var running = job
        running.running = true
        looks.found(running, canTakeOver: true, waiting: false, at: 100)
        XCTAssertFalse(looks.mayStart(at: 100))
        XCTAssertEqual(looks.refusals, 4)
        // Switched off in Login Items, then on again: launchd is asked at once.
        var off = job
        off.switchedOff = true
        looks.found(off, canTakeOver: false, waiting: false, at: 160)
        XCTAssertEqual(looks.refusals, 0)
        looks.found(job, canTakeOver: true, waiting: false, at: 170)
        XCTAssertTrue(looks.mayStart(at: 170))
        XCTAssertTrue(looks.due(at: 170))
    }

    func testTheWindowOpenedOrCheckAgainLooksNowAndMayAskLaunchdAtOnce() {
        var looks = LaunchPolicy.JobLooks()
        looks.found(job, canTakeOver: true, waiting: false, at: 0)
        for _ in 0..<5 { looks.refused(at: 0) }
        for _ in 0..<20 { looks.found(job, canTakeOver: true, waiting: false, at: 1) }
        XCTAssertFalse(looks.due(at: 30))
        XCTAssertFalse(looks.mayStart(at: 30))
        looks.lookNow()
        XCTAssertTrue(looks.due(at: 30))
        XCTAssertTrue(looks.mayStart(at: 30))
        XCTAssertEqual(looks.refusals, 0)
    }

    func testAJobNotLoadedIsLoadedOnlyOnceItWasSeenSoForTheSettlingTime() {
        let settle = LaunchPolicy.JobLooks.loadSettle
        var looks = LaunchPolicy.JobLooks()
        var notLoaded = job
        notLoaded.loaded = false
        looks.found(notLoaded, canTakeOver: true, waiting: false, at: 100)
        XCTAssertFalse(looks.loadSettled(at: 100))
        XCTAssertFalse(looks.loadSettled(at: 100 + settle - 1))
        looks.found(notLoaded, canTakeOver: true, waiting: false, at: 120)
        XCTAssertTrue(looks.loadSettled(at: 100 + settle), "counted from the first sight")
        XCTAssertTrue(looks.due(at: 100 + settle))
        // The job's file written anew (the installer, which loads the job itself): counted afresh.
        looks.note(fileStamp: 1)
        looks.note(fileStamp: 2)
        looks.found(notLoaded, canTakeOver: true, waiting: false, at: 150)
        XCTAssertFalse(looks.loadSettled(at: 150 + settle - 1))
        XCTAssertTrue(looks.loadSettled(at: 150 + settle))
        // Loaded, or one that cannot take over: nothing to load.
        looks.found(job, canTakeOver: true, waiting: false, at: 200)
        XCTAssertFalse(looks.loadSettled(at: 500))
        looks.found(notLoaded, canTakeOver: false, waiting: false, at: 300)
        XCTAssertFalse(looks.loadSettled(at: 500))
        XCTAssertEqual(settle, 40)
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
