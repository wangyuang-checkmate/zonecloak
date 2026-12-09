import XCTest
@testable import ZCCore

/// Adversarial review of the 0.4.4 Check Now fix (6cc2cb07): ways the "never while the session
/// ends" quiet and the "cut short is not verified" rule still fail.
final class ManualCheckAdversarialTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"

    /// The facts the app hands `NotificationPolicy` after the agent's `.changed` (as
    /// `AgentWindow.state()` builds them).
    private func facts(_ sim: AgentSim) -> NotificationFacts {
        var input = WindowSamples.input(sim.agent.helper, client: sim.agent.client)
        input.protection = sim.agent.snapshot(at: sim.time)
        input.helper = sim.agent.helper
        input.automation.notifications = true
        return NotificationFacts(input, windowFrontmost: false, now: sim.mono)
    }

    private func confirmedAgent() -> AgentSim {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        XCTAssertEqual(sim.status.exit, .confirmed(tokyo))
        sim.clear()
        return sim
    }

    /// A check by hand that proposed a new exit (London) waits for the helper's word: the
    /// heartbeat that asks for it is in flight, and the window still says "Checking…". The VPN
    /// client now leaves global mode: requests stop, the agent unconfirms its exit. The helper's
    /// answer to the heartbeat built before that change still composes London as confirmed, and
    /// that stale word is told as "verified" for a check whose requests the agent already knows
    /// have stopped.
    func testACheckByHandWaitingForTheHelperWhenRequestsStopIsNotToldAsVerified() {
        let sim = confirmedAgent()
        sim.chooseANodeInLondon()
        var settled = 0.0
        while sim.agent.exit.status != .unstable || sim.agent.exit.manualCheckRunning, settled < 60 {
            sim.advance(0.5)
            settled += 0.5
        }
        XCTAssertEqual(sim.agent.exit.status, .unstable)

        sim.heartbeatLatency = 1
        var state = NotificationState()
        _ = NotificationPolicy.step(&state, facts(sim))
        sim.send(.manualCheck)
        var waited = 0.0
        while sim.agent.manualAwaitsHelper != true, waited < 120 {
            sim.advance(0.01)
            waited += 0.01
        }
        XCTAssertEqual(sim.agent.manualAwaitsHelper, true, "the heartbeat that asks for the helper's word is in flight")
        XCTAssertTrue(sim.agent.manualCheck.running, "the window still says Checking…")

        sim.mode = .rule
        sim.send(.clientRead(sim.observation(), full: true))
        XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: true, client: sim.agent.client), "requests stopped")
        XCTAssertNotEqual(sim.agent.exit.status, .confirmed(london), "the agent itself no longer says confirmed")
        XCTAssertTrue(sim.agent.manualCheck.running)

        waited = 0
        var told: UserNotification?
        while sim.agent.manualCheck.answered == 0, waited < 10 {
            sim.clear()
            sim.advance(0.01)
            waited += 0.01
            if sim.actions.contains(.changed), let made = NotificationPolicy.step(&state, facts(sim)) { told = made }
        }
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
        XCTAssertNotEqual(facts(sim).manualVerdict, .verified,
                          "requests stopped before the answer, yet the helper's stale word is told as verified")
        XCTAssertNotEqual(told?.body, Strings.text(.ntfManualVerified, .en))
    }

    /// The agent heard that the session is ending; the helper restarted during it and forgot (its
    /// session's ending is in memory), so only the agent's own word makes the notifications quiet
    /// (`NotificationFacts.sessionEnding`). The VPN goes down meanwhile: the apps freeze, and the
    /// freeze is held, rightly. The logout was cancelled, which the system does not say: the
    /// agent's word lapses after `sessionEndingLimit`. But `agentSessionEnding` is not part of
    /// what the agent compares to say `.changed` (`ProtectionAgent.Shown`), and the held freeze
    /// asks for no wake, so the app never steps its notifications again: the freeze, which the
    /// facts now allow to be told, is never told.
    func testAFreezeHeldOnlyByTheAgentsOwnSessionEndingIsToldOnceThatEndingLapses() {
        let sim = confirmedAgent()
        var state = NotificationState()
        _ = NotificationPolicy.step(&state, facts(sim))

        sim.send(.sessionEnding)
        sim.advance(1)
        sim.restartHelper()
        sim.status.lock = LockState(frozen: true, reasons: [.noTunnel], since: AgentSim.start)

        // The app as it runs: a step at every `.changed`, and at the time `wake` names.
        var told: [UserNotification] = []
        var wakeAt: Double?
        var elapsed = 0.0
        while elapsed < ProtectionAgent.sessionEndingLimit + 120 {
            sim.clear()
            sim.advance(1)
            elapsed += 1
            let due = wakeAt.map { sim.mono >= $0 } ?? false
            if sim.actions.contains(.changed) || due {
                if let made = NotificationPolicy.step(&state, facts(sim)) { told.append(made) }
                wakeAt = NotificationPolicy.wake(state, now: sim.mono)
            }
        }
        XCTAssertEqual(facts(sim).headline, .frozen, "the apps are frozen")
        XCTAssertFalse(sim.agent.sessionEnding(at: sim.time), "the agent's word on the ending has lapsed")
        XCTAssertFalse(facts(sim).sessionEnding, "nothing makes the notifications quiet any more")
        // What a step with these facts would tell: the freeze (on a copy, the app's state is not touched).
        var probe = state
        XCTAssertEqual(NotificationPolicy.step(&probe, facts(sim))?.id, NotificationPolicy.ID.frozen, "the facts allow it now")
        XCTAssertEqual(told.map(\.id), [NotificationPolicy.ID.frozen], "but the app was never asked to step again: the freeze is never told")
    }
}
