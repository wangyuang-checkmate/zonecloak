import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, after the second review of the macOS layer: the agent's fresh measurement reaches the
/// helper behind a heartbeat that says it had the apply (whichever status named it first).
final class MacFix046R2Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let tokyo = "Asia/Tokyo"

    private func applyIn(_ sim: AgentSim) -> Timestamp {
        let applied = sim.wall
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: applied)
        sim.guardMemory = memory
        return applied
    }

    private func index(_ actions: [ProtectionAgentAction], _ match: (ProtectionAgentAction) -> Bool) -> [Int] {
        actions.indices.filter { match(actions[$0]) }
    }

    private func isHeartbeat(_ action: ProtectionAgentAction) -> Bool {
        if case .send(.heartbeat) = action { return true } else { return false }
    }

    private func isSubmission(_ action: ProtectionAgentAction) -> Bool {
        if case .send(.submitExit) = action { return true } else { return false }
    }

    // MARK: 1. The fresh measurement counts

    func testTheFreshSubmissionGoesOutBehindAHeartbeatSentOnceTheAgentHadTheApply() throws {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(30)
        sim.clear()
        let applied = applyIn(sim)
        sim.status.tunnelGuardApplied = applied
        sim.advance(15)
        // The helper counts the first submission after the apply was named: the measurement
        // confirms it, long before the window ends.
        XCTAssertEqual(sim.guardCounted.first, true, "\(sim.actions)")
        XCTAssertEqual(sim.guardCounted.count, 1)
        // The order the helper receives: a heartbeat whose answer names the apply, a heartbeat
        // sent once the agent had that answer, then the submission.
        let actions = sim.actions
        let submission = try XCTUnwrap(index(actions, isSubmission).first)
        XCTAssertGreaterThanOrEqual(index(actions, isHeartbeat).filter { $0 < submission }.count, 2)
    }

    func testAStatusRequestThatNamesTheApplyFirstStillLeadsToACountedMeasurement() throws {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(32)
        sim.clear()
        let applied = applyIn(sim)
        sim.status.tunnelGuardApplied = applied
        // The window's administrative request: the service asks for the status at once, and its
        // answer is the first to name the apply (the next heartbeat is seconds away).
        sim.answerAStatusRequest()
        sim.advance(15)
        XCTAssertEqual(sim.guardCounted.first, true, "\(sim.actions)")
        let actions = sim.actions
        let submission = try XCTUnwrap(index(actions, isSubmission).first)
        XCTAssertGreaterThanOrEqual(index(actions, isHeartbeat).filter { $0 < submission }.count, 1)
    }

    func testWithoutTheHeartbeatTheSubmissionWouldNotCount() {
        // The helper's half alone: a submission that arrives after the naming answer but before
        // the next heartbeat is not counted (what the agent's extra heartbeat is for).
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        TunnelGuard.noteHeartbeat(&memory)
        TunnelGuard.noteNamed(&memory, sent: t0)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.unchanged)))
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.unchanged)))
    }
}
