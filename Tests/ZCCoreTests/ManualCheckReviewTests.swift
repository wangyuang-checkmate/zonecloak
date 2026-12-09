import XCTest
@testable import ZCCore

/// Review of 0.4.4 P-A (Check Now feedback): the answer to a check by hand must stay quiet while
/// the user's session ends.
final class ManualCheckReviewTests: XCTestCase {
    /// The facts the app hands `NotificationPolicy` after the agent's `.changed`: the window's
    /// input built from the agent's own snapshot and helper status (as `AgentWindow.state()` does).
    private func facts(_ sim: AgentSim) -> NotificationFacts {
        var input = WindowSamples.input(sim.agent.helper, client: sim.agent.client)
        input.protection = sim.agent.snapshot(at: sim.time)
        input.helper = sim.agent.helper
        input.automation.notifications = true
        return NotificationFacts(input, windowFrontmost: false, now: sim.mono)
    }

    /// The user clicks Check Now from the menu, then logs out while that check runs. The system's
    /// announcement reaches the agent (`.sessionEnding`): its gate closes at once, the check by
    /// hand ends and counts as answered in that very step, and `.changed` makes the app step its
    /// notifications. The helper has not yet said the session is ending (its answer to
    /// `sessionEnding` is no status), so the headline is not `.sessionEnding` and the answer to
    /// Check Now is posted during the logout, where it must stay quiet.
    func testTheAnswerToACheckByHandEndedByTheSessionEndingIsNotPosted() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms("Asia/Tokyo")
        sim.advance(30)
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&state, facts(sim)))

        sim.send(.manualCheck)
        XCTAssertTrue(sim.agent.manualCheck.running)
        XCTAssertNil(NotificationPolicy.step(&state, facts(sim)), "nothing to tell at the click")

        sim.clear()
        sim.send(.sessionEnding)
        XCTAssertTrue(sim.agent.sessionEnding(at: sim.time), "the agent knows the session is ending")
        XCTAssertTrue(sim.actions.contains(.changed), "the app steps its notifications now")
        let told = NotificationPolicy.step(&state, facts(sim))
        XCTAssertNil(told, "an answer to Check Now was posted while the session ends: \(told?.body ?? "")")
    }

    /// The user clicks Check Now, and while that check runs the VPN client leaves global mode
    /// (the agent reads it in rule mode). Requests stop, the check is abandoned without a
    /// conclusion, and the click is answered at once. The helper has not yet heard of the change,
    /// so its status still says the exit is confirmed, and the answer says "verified" for a check
    /// that never finished, while the window's own reason (the client is not in global mode) is
    /// what `manualVerdict`'s comment promises: "A check that could not finish because requests
    /// stopped says why they did."
    func testACheckByHandCutShortByTheClientLeavingGlobalModeIsNotToldAsVerified() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms("Asia/Tokyo")
        sim.advance(30)
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&state, facts(sim)))

        sim.send(.manualCheck)
        XCTAssertTrue(sim.agent.manualCheck.running)
        sim.mode = .rule
        sim.send(.clientRead(sim.observation(), full: true))
        XCTAssertFalse(sim.agent.exit.manualCheckRunning, "requests stopped under the check")
        XCTAssertEqual(sim.agent.manualCheck.answered, 1, "the click is answered in this step")
        XCTAssertNotEqual(facts(sim).manualVerdict, .verified, "no check finished: nothing was verified")
        let told = NotificationPolicy.step(&state, facts(sim))
        XCTAssertNotEqual(told?.body, Strings.text(.ntfManualVerified, .en))
        // A moment later, with the helper's word on the report that followed, the window itself
        // no longer says verified: the notification told what was stale by then.
        sim.advance(1)
        XCTAssertNotEqual(facts(sim).manualVerdict, .verified, "what the window says once the helper has answered")
    }

    /// A check by hand that concludes is answered by what it found: verified, with no reason
    /// left over from an earlier click that requests stopping cut short.
    func testACheckByHandThatConcludesAfterOneCutShortIsToldAsVerified() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms("Asia/Tokyo")
        sim.advance(30)
        sim.send(.manualCheck)
        sim.mode = .rule
        sim.send(.clientRead(sim.observation(), full: true))
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
        XCTAssertEqual(sim.agent.manualCheck.cutShortBecause, .clientNotGlobal)
        XCTAssertEqual(facts(sim).manualVerdict, .notVerified(.rClientNotGlobal))

        // Back in global mode, once the helper has confirmed again: a new click, and a check that
        // concludes.
        sim.mode = .global
        sim.send(.clientRead(sim.observation(), full: true))
        sim.advance(60)
        XCTAssertEqual(sim.agent.helper?.exit, .confirmed("Asia/Tokyo"))
        sim.send(.manualCheck)
        XCTAssertTrue(sim.agent.manualCheck.running)
        XCTAssertNil(sim.agent.manualCheck.cutShortBecause, "a new click starts afresh")
        sim.advance(30)
        XCTAssertEqual(sim.agent.manualCheck.answered, 2)
        XCTAssertNil(sim.agent.manualCheck.cutShortBecause)
        XCTAssertEqual(facts(sim).manualVerdict, .verified)
    }

    /// ExitFollow tells a check by hand that requests stopping ended from one that concluded.
    func testRequestsStoppingUnderACheckByHandMarkItCutShortAndAConclusionDoesNot() {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertFalse(sim.state.manualCheckRunning)
        XCTAssertFalse(sim.state.manualCheckCutShort, "it concluded")

        sim.advance(60)
        sim.send(.manualCheck)
        XCTAssertTrue(sim.state.manualCheckRunning)
        sim.pathClear = false
        sim.send(.tick)
        XCTAssertFalse(sim.state.manualCheckRunning)
        XCTAssertTrue(sim.state.manualCheckCutShort, "requests stopped under it")

        sim.pathClear = true
        sim.send(.tick)
        sim.advance(60)
        sim.send(.manualCheck)
        XCTAssertFalse(sim.state.manualCheckCutShort, "a new click starts afresh")
        sim.runCheck()
        XCTAssertFalse(sim.state.manualCheckCutShort)
    }

    /// While the agent itself knows the session is ending, a click cannot start a check and says
    /// so, and nothing is told, though the helper has not said it yet and the headline is not
    /// `.sessionEnding`.
    func testWhileTheAgentKnowsTheSessionIsEndingNothingIsToldAndNoCheckCanStart() {
        var input = WindowSamples.input(WindowSamples.helper())
        input.protection.agentSessionEnding = true
        XCTAssertNotEqual(ProtectionHeadline(input), .sessionEnding, "the helper has not said it")
        XCTAssertEqual(MenuModel.checkNowOutcome(input), .cannotNow(.sessionEnding))
        input.protection.manualCheck.answered = 1
        let made = NotificationFacts(input, windowFrontmost: false, now: 50)
        XCTAssertTrue(made.sessionEnding)
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&state, made))
        XCTAssertNil(NotificationPolicy.step(&state, made, event: .updateFailed), "no event is told either")
    }
}
