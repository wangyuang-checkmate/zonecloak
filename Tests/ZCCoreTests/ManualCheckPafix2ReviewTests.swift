import XCTest
@testable import ZCCore

/// Review of d31f1ec8: a check by hand waiting for the helper's word, where that very word says
/// requests stop (the tunnel went down while the heartbeat was in flight).
final class ManualCheckPafix2ReviewTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"

    private func facts(_ sim: AgentSim) -> NotificationFacts {
        var input = WindowSamples.input(sim.agent.helper, client: sim.agent.client)
        input.protection = sim.agent.snapshot(at: sim.time)
        input.helper = sim.agent.helper
        input.automation.notifications = true
        return NotificationFacts(input, windowFrontmost: false, now: sim.mono)
    }

    /// The heartbeat that asks for the helper's word on London is in flight. The Mac goes offline
    /// meanwhile: the helper's answer to it names `.offline` in its lock (path not clear, requests
    /// stop) and still composes London as confirmed from the report. `answered` answers the click
    /// with that word (manualAwaitsHelper == true) before `settleManualCheck` looks at whether
    /// requests still run, so the click is told as "verified" while the Mac is offline.
    func testTheHelpersWordThatItselfStopsRequestsIsNotToldAsVerified() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        XCTAssertEqual(sim.status.exit, .confirmed(tokyo))
        sim.clear()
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

        XCTAssertTrue(sim.agent.pathClear(at: sim.time), "requests run as far as the agent knows")
        XCTAssertEqual(sim.agent.manualCheck.answered, 0)

        // The Mac went offline after that heartbeat went out: the helper, which composes its
        // status when the heartbeat reaches it, answers it with `.offline` in its lock (the agent
        // hears of it from this answer only) and London composed as confirmed from the report.
        let report = sim.heartbeats.last!.report
        var reply = sim.status
        XCTAssertEqual(reply.exit, .confirmed(london), "the helper composes London from the report")
        reply.lock = LockState(frozen: true, reasons: [.offline], since: sim.wall)
        sim.advance(0.5)
        let actions = sim.agent.handle(.helperAnswered(.heartbeat(report), .status(reply)), at: sim.time)
        var told: UserNotification?
        if actions.contains(.changed) { told = NotificationPolicy.step(&state, facts(sim)) }
        XCTAssertEqual(sim.agent.manualCheck.answered, 1)
        XCTAssertFalse(sim.agent.pathClear(at: sim.time), "requests stopped: the path is not clear")
        XCTAssertFalse(ExitFollow.requestsAllowed(pathClear: sim.agent.pathClear(at: sim.time), client: sim.agent.client))
        XCTAssertNotNil(told, "the answer to the click is told")
        XCTAssertNotEqual(facts(sim).manualVerdict, .verified, "offline, yet the click is verified")
        XCTAssertNotEqual(told?.body, Strings.text(.ntfManualVerified, .en), "told as verified while offline")
    }
}
