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
}
