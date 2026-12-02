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
}
