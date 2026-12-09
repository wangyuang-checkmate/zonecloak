import XCTest
@testable import ZCCore

/// Location Services are off only as the agent reads them (0.4.4, gaps A and B): locationd's file
/// says what the helper wrote, CoreLocation in the user's session says what locationd holds.
/// - A: the file alone never makes the fix applied; without an agent reading it is pending, and a
///   reading of "on" while it stood applied puts it back to pending, then cannot on this Mac after
///   the usual limit, which is where `LocationRetry` tries again.
/// - B: the helper's status says "Location Services still on" whenever the agent reads them on, or
///   the fix is cannot on this Mac, once.
final class LocationVerifiedByAgentTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    /// A Mac whose locationd file reads off already: the fix plans no step.
    private var fileOff: FixFacts {
        FixFacts(locationServices: false, cityKeys: [:], networkServices: [], uplinkHasIPv4: true,
                 names: FixFacts.Names(computerName: "MacBook Pro", localHostName: "MacBook-Pro", hostName: "MacBook-Pro"),
                 modelFamily: "MacBook Pro", ipconfigVerbose: false)
    }

    private func wanting() -> HelperFixState {
        var state = HelperFixState()
        state.setWanted([.locationServicesOff])
        return state
    }

    /// A run at the helper's start, as Fixes.swift composes it, of a file that reads off: nothing
    /// written; locationd restarted alone only where `restartsLocationdAlone` says so (here: an
    /// agent that reads them on), and that restart stops nothing (`.refused`) unless `restart`.
    private func startRun(_ state: inout HelperFixState, agentReading: Bool?, restart: LocationdRestart.Outcome = .refused,
                          at now: Timestamp) {
        let wanted: Set<FixID> = [.locationServicesOff]
        let steps = FixPlan.plan(current: fileOff, wanted: wanted, exitCountry: nil)
        XCTAssertEqual(steps, [], "the file reads off: no step")
        let restarts = HelperFixes.restartsLocationdAlone(scope: .start, tried: wanted, steps: steps, status: state.status[.locationServicesOff],
                                                          originalOnRecord: false, agentReading: agentReading, file: false)
        let run = HelperFixRun(tried: wanted, planned: wanted, statusBefore: state.status, steps: steps, remaining: steps, blockers: [],
                               carriedOut: [], location: restarts ? .restartedAlone(restart) : .nothing, ipv6OnRecord: false,
                               agentReading: agentReading)
        _ = state.take(run, now: now)
    }

    func testTheFileReadingOffWithNoAgentReadingLeavesTheFixPendingNotApplied() {
        var state = wanting()
        startRun(&state, agentReading: nil, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertNotEqual(state.report[.locationServicesOff], .applied)
        // No agent for a long while (a Mac at the login window): still pending, never impossible
        // and never applied by the passing of time.
        XCTAssertNil(state.checkLocation(agentReading: nil, now: t0 + 600))
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
    }

    func testAStartRunThatStoodAppliedBeforeIsPendingAgainUntilTheAgentReads() {
        var state = wanting()
        state.status[.locationServicesOff] = .applied
        startRun(&state, agentReading: nil, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
    }

    func testTheAgentReadingOffMakesTheFixApplied() {
        var state = wanting()
        startRun(&state, agentReading: nil, at: t0)
        XCTAssertEqual(state.checkLocation(agentReading: false, now: t0 + 1), "fix locationServicesOff: applied")
        XCTAssertEqual(state.status[.locationServicesOff], .applied)
        XCTAssertNil(state.locationWrittenAt)
        // A run with the agent's reading of off in hand: applied at once.
        var other = wanting()
        startRun(&other, agentReading: false, at: t0)
        XCTAssertEqual(other.status[.locationServicesOff], .applied)
    }

    func testAnAgentReadingOfOnWhileAppliedIsNoLongerAppliedAndAfterTheLimitCannotOnThisMac() {
        var state = wanting()
        startRun(&state, agentReading: false, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .applied)
        // Turned on again (by the user, or by macOS after an update).
        XCTAssertEqual(state.checkLocation(agentReading: true, now: t0 + 100), "fix locationServicesOff: pending")
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertEqual(state.locationWrittenAt, t0 + 100, "the check's limit counts from the reading")
        XCTAssertNil(state.checkLocation(agentReading: true, now: t0 + 105))
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertEqual(state.checkLocation(agentReading: true, now: t0 + 100 + HelperFixes.locationCheckLimit + 1),
                       "fix locationServicesOff: cannotOnThisMac")
        XCTAssertEqual(state.status[.locationServicesOff], .cannotOnThisMac)
        XCTAssertNil(state.locationWrittenAt)
        // And from there the retry tries the fix again, as for any reading of on.
        var retry = LocationRetry()
        XCTAssertTrue(retry.due(wanted: true, status: state.status[.locationServicesOff], agentReading: true, busy: false, now: t0 + 120))
    }

    func testWhilePendingTheRetryWaitsForTheVerdict() {
        var state = wanting()
        startRun(&state, agentReading: false, at: t0)
        _ = state.checkLocation(agentReading: true, now: t0 + 100)
        var retry = LocationRetry()
        XCTAssertFalse(retry.due(wanted: true, status: state.status[.locationServicesOff], agentReading: true, busy: false, now: t0 + 101))
    }

    func testAFirstReadingOfOnStartsTheClockOfAFixPendingWithoutAWrite() {
        var state = wanting()
        startRun(&state, agentReading: nil, at: t0)
        XCTAssertNil(state.locationWrittenAt, "nothing was written: no clock yet")
        XCTAssertNotNil(state.checkLocation(agentReading: true, now: t0 + 30), "the change is worth saving")
        XCTAssertEqual(state.locationWrittenAt, t0 + 30)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertNil(state.checkLocation(agentReading: true, now: t0 + 31), "the clock is not started again")
        XCTAssertEqual(state.checkLocation(agentReading: true, now: t0 + 30 + HelperFixes.locationCheckLimit + 1),
                       "fix locationServicesOff: cannotOnThisMac")
    }

    func testAnAppliedFixReadOnByTheAgentAtARunIsPendingNotApplied() {
        var state = wanting()
        state.status[.locationServicesOff] = .applied
        // Read on at a start: locationd is restarted alone, and the agent's check decides from now.
        startRun(&state, agentReading: true, restart: .restarted, at: t0)
        XCTAssertEqual(state.status[.locationServicesOff], .pending)
        XCTAssertEqual(state.locationWrittenAt, t0)
        // A restart that stopped nothing: impossible on this Mac, never applied.
        var other = wanting()
        other.status[.locationServicesOff] = .applied
        startRun(&other, agentReading: true, restart: .refused, at: t0)
        XCTAssertEqual(other.status[.locationServicesOff], .cannotOnThisMac)
    }

    func testAFixFoundImpossibleBeforeStaysSoWhenTheFileReadsOff() {
        XCTAssertEqual(HelperFixes.locationAfterRun(.applied, before: .cannotOnThisMac, did: .nothing, agentReading: true).status, .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationAfterRun(.applied, before: .cannotOnThisMac, did: .nothing, agentReading: nil).status, .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationAfterRun(.applied, before: .cannotOnThisMac, did: .nothing, agentReading: false).status, .applied)
    }

    func testTheLocationCheckTurnsAppliedIntoPendingOnAReadingOfOn() {
        XCTAssertEqual(HelperFixes.locationCheck(current: .applied, writtenAt: nil, agentReading: true, now: t0), .pending)
        XCTAssertNil(HelperFixes.locationCheck(current: .applied, writtenAt: nil, agentReading: nil, now: t0))
        XCTAssertEqual(HelperFixes.locationCheck(current: .applied, writtenAt: nil, agentReading: false, now: t0), .applied)
    }

    func testAFixNotWantedIsNotChecked() {
        var state = HelperFixState()
        state.setWanted([.cityKeysRemoved])
        XCTAssertNil(state.checkLocation(agentReading: true, now: t0))
        XCTAssertNil(state.status[.locationServicesOff])
    }

    // MARK: Gap B

    func testTheStatusSaysLocationServicesStillOnWheneverTheAgentReadsThemOn() {
        let base: [CannotHide] = [.helperVisible, .linkChangeTime]
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .applied, agentReading: true), base + [.locationServicesStillOn])
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .pending, agentReading: true), base + [.locationServicesStillOn])
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: nil, agentReading: true), base + [.locationServicesStillOn],
                       "on is on, whether or not the fix is chosen")
    }

    func testTheStatusSaysLocationServicesStillOnWhenTheFixCannotBeMade() {
        let base: [CannotHide] = [.helperVisible]
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .cannotOnThisMac, agentReading: nil), base + [.locationServicesStillOn])
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .cannotOnThisMac, agentReading: false), base + [.locationServicesStillOn])
    }

    func testTheStatusSaysNothingOfLocationServicesWhenTheyReadOffOrAreNotKnown() {
        let base: [CannotHide] = [.helperVisible, .prebootStale]
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .applied, agentReading: false), base)
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .pending, agentReading: nil), base)
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: nil, agentReading: nil), base)
    }

    func testLocationServicesStillOnIsSaidOnce() {
        let base: [CannotHide] = [.helperVisible, .locationServicesStillOn]
        XCTAssertEqual(HelperFixes.cannotHide(base, locationFix: .cannotOnThisMac, agentReading: true), base)
    }

    // MARK: The window

    func testTheLocationAdviceSaysWhatLocationServicesOnMeans() {
        let en = Strings.text(.adLocationText, .en)
        let zh = Strings.text(.adLocationText, .zhHans)
        for app in ["Maps", "Weather", "Find My"] { XCTAssertTrue(en.contains(app), app) }
        XCTAssertTrue(en.contains("While Location Services is on"))
        XCTAssertTrue(en.contains("whatever the VPN"))
        for app in ["“地图”", "“天气”", "“查找”"] { XCTAssertTrue(zh.contains(app), app) }
        XCTAssertTrue(zh.contains("定位服务开启时"))
        XCTAssertTrue(zh.contains("与 VPN 无关"))
        XCTAssertEqual(Strings.text(.btnOpenLocation, .zhHans), "前往定位服务")
    }
}
