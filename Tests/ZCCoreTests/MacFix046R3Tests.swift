import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, after the third review of the macOS layer: only a
/// heartbeat's answer names the tunnel guard's apply, and the agent measures afresh only for one;
/// a look forgets a failure of a fix that is not wanted before anything else; the stop gives pf's
/// references back with times of its own, never one twice, and an earlier apply's too.
///
/// Each test here fails on main 4b0bf3cb: either the behaviour differs there (named in the test;
/// the two AgentSim tests were run there with main's helper rule in the sim) or the function it
/// calls did not exist there (`TunnelGuard.statusAnswer`, `noteLook`, `tokenGone`,
/// `stopToolLimit`, `tokensToRelease(earlier:released:)`).
final class MacFix046R3Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let tokyo = "Asia/Tokyo"

    private func statusNaming(_ applied: Timestamp?) -> HelperStatus {
        var status = HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:],
                                  cannotHide: [])
        status.tunnelGuardApplied = applied
        return status
    }

    // MARK: 1. Only a heartbeat's answer names the apply

    func testOnlyAHeartbeatsAnswerNamesTheApply() {
        let report = AgentReport(version: "0.4.6", exit: .unconfirmed)
        let others: [HelperRequest] = [.status, .selfTest, .sessionEnding, .sessionResumed, .listSavedWiFi]
        for request in others {
            var memory = TunnelGuardMemory()
            TunnelGuard.noteApplied(&memory, now: t0)
            let sent = TunnelGuard.statusAnswer(statusNaming(t0), to: request, &memory)
            XCTAssertNil(sent.tunnelGuardApplied, "\(request)")
            XCTAssertFalse(memory.namedToAgent, "\(request)")
        }
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        let sent = TunnelGuard.statusAnswer(statusNaming(t0), to: .heartbeat(report), &memory)
        XCTAssertEqual(sent.tunnelGuardApplied, t0)
        XCTAssertTrue(memory.namedToAgent)
        // An earlier apply's time names nothing now.
        var other = TunnelGuardMemory()
        TunnelGuard.noteApplied(&other, now: t0 + 50)
        _ = TunnelGuard.statusAnswer(statusNaming(t0), to: .heartbeat(report), &other)
        XCTAssertFalse(other.namedToAgent)
    }

    /// The reviewer's interleaving: the service's `.status` request S goes out after the apply; the
    /// agent's routine heartbeat H leaves before S's answer reaches it; then a submission of a check
    /// that started before the apply. The helper sees S, H, the submission. On main, S's answer
    /// named the apply and H then said the agent had it: the stale submission counted.
    func testAHeartbeatSentBeforeAStatusAnswerReachedTheAgentLetsNoStaleSubmissionCount() throws {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        let stale = try XCTUnwrap(sim.lastSubmissionTaken, "a check before the apply submitted its exit")
        sim.clear()
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: sim.wall)
        sim.guardMemory = memory
        sim.status.tunnelGuardApplied = sim.wall
        // H's answer is slow, so that the submission reaches the helper between H and the next
        // heartbeat; S's answer reaches the agent only after all of it.
        sim.heartbeatLatency = 2
        sim.answerAStatusRequest(after: 20)
        var waited = 0.0
        while sim.heartbeats.isEmpty, waited < 10 {
            sim.advance(0.1)
            waited += 0.1
        }
        XCTAssertEqual(sim.heartbeats.count, 1, "H went out and reached the helper")
        XCTAssertNil(sim.agent.guardApplySeen, "nothing named the apply to the agent yet")
        sim.helperTakes(stale)
        XCTAssertEqual(sim.guardCounted, [false], "sent before the agent had the apply: it must not count")
        // H's answer names the apply: the agent measures afresh behind a heartbeat, and that counts.
        sim.heartbeatLatency = 0.05
        sim.advance(20)
        XCTAssertEqual(sim.guardCounted.last, true, "\(sim.actions)")
    }

    /// The agent's half alone: a `.status` answer that names an apply (from a helper that would
    /// still name it there) starts no fresh measurement; a heartbeat's answer does. On main the
    /// agent measured for whichever status named it first.
    func testTheAgentMeasuresAfreshOnlyForAHeartbeatsAnswer() {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        sim.clear()
        let applied = sim.wall
        sim.status.tunnelGuardApplied = nil
        sim.deliverAnswer(.status, statusNaming(applied).with(sim.status))
        sim.advance(12)
        XCTAssertNil(sim.agent.guardApplySeen)
        XCTAssertTrue(sim.submissions.isEmpty)
        sim.status.tunnelGuardApplied = applied
        sim.advance(12)
        XCTAssertEqual(sim.agent.guardApplySeen, applied)
        XCTAssertEqual(sim.submissions.count, 1)
    }

    // MARK: 2. A look forgets a failure of a fix that is not wanted, before anything else

    func testALookOfAFixThatIsNotWantedForgetsAFailure() {
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        TunnelGuard.noteDecided(.restore(.notConfirmed), &memory, now: t0 + 90)
        TunnelGuard.noteLook(&memory, wanted: true)
        XCTAssertTrue(TunnelGuard.holding(memory, now: t0 + 100), "wanted: the hold stands")
        TunnelGuard.noteLook(&memory, wanted: false)
        XCTAssertFalse(TunnelGuard.holding(memory, now: t0 + 101))
        XCTAssertEqual(memory, TunnelGuardMemory())
    }

    // MARK: 3. pf's references at a stop

    func testNoReferenceIsReleasedTwiceAndAnEarlierOneIsReleasedToo() {
        let listed: Set<String> = ["11", "12", "13"]
        // A look's restore gave 11 back and reads pf before it drops it from the record: the stop
        // in between does not give the value back again (pf may have handed it to another tool).
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: nil, listed: listed, released: ["11"]), [])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "11", pending: "12", listed: listed, released: ["11"]), ["12"])
        // An apply replaced 13 on record with 12 and has not given 13 back: the stop does.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "12", pending: nil, earlier: ["13"], listed: listed), ["12", "13"])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "12", pending: "12", earlier: ["13"], listed: ["12"]), ["12"])
        // Not read: none, never blindly.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "12", pending: nil, earlier: ["13"], listed: nil), [])
    }

    func testAReferenceGivenBackIsGoneWhateverPfListsAfterwards() {
        XCTAssertTrue(TunnelGuard.tokenGone(nil, listedAfter: nil, released: []))
        XCTAssertTrue(TunnelGuard.tokenGone("11", listedAfter: ["11"], released: ["11"]), "listed again: another tool's")
        XCTAssertTrue(TunnelGuard.tokenGone("11", listedAfter: ["12"], released: []))
        XCTAssertFalse(TunnelGuard.tokenGone("11", listedAfter: ["11"], released: []))
        XCTAssertFalse(TunnelGuard.tokenGone("11", listedAfter: nil, released: []), "not read: not gone")
    }

    func testTheStopsReleasesHaveTimeOfTheirOwnWhenTheBudgetIsSpent() {
        // The take-back's budget spent by the thaw and the lease and DNS restores before it.
        var now = 100.0
        let budget = StopTakeBack.limit(start: now) { now }
        now += StopTakeBack.budget
        XCTAssertNil(budget.next())
        // The references and each release still run, each within its own short time.
        let own = TunnelGuard.stopToolLimit()
        for _ in 0..<4 { XCTAssertEqual(own.next(), TunnelGuard.stopTool) }
    }
}

private extension HelperStatus {
    /// `self`'s apply time on a copy of `other`.
    func with(_ other: HelperStatus) -> HelperStatus {
        var out = other
        out.tunnelGuardApplied = tunnelGuardApplied
        return out
    }
}
