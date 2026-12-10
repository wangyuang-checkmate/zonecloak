import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, after the second review of the macOS layer: the agent's fresh measurement reaches the
/// helper behind a heartbeat that says it had the apply (whichever status named it first); the
/// guard waits for an agent that cannot read the apply instead of counting windows nobody could
/// confirm; turning the fix off forgets a failure even with nothing on record; the stop's
/// take-back and pf's locked writes run against a deadline, not a fixed time per tool; `admin
/// pause-tunnel-guard` says when no helper ran.
final class MacFix046R2Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let tokyo = "Asia/Tokyo"
    private let node4 = IPAddress("198.51.100.9")!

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

    /// After the third review: a `.status` request right after the apply (the window's
    /// administrative request) names nothing (`TunnelGuard.statusAnswer`; on main the helper noted
    /// it as named); the next heartbeat's answer does, and the measurement then counts.
    func testAStatusRequestRightAfterTheApplyNamesNothingAndTheHeartbeatsAnswerStillLeadsToACountedMeasurement() throws {
        let sim = AgentSim()
        sim.runUntilTheHelperConfirms(tokyo)
        sim.advance(32)
        sim.clear()
        let applied = applyIn(sim)
        sim.status.tunnelGuardApplied = applied
        sim.answerAStatusRequest()
        XCTAssertEqual(sim.guardMemory?.namedToAgent, false, "a .status answer names nothing")
        sim.advance(15)
        XCTAssertEqual(sim.guardCounted.first, true, "\(sim.actions)")
        let actions = sim.actions
        let submission = try XCTUnwrap(index(actions, isSubmission).first)
        XCTAssertGreaterThanOrEqual(index(actions, isHeartbeat).filter { $0 < submission }.count, 1)
    }

    func testWithoutTheHeartbeatTheSubmissionWouldNotCount() {
        // The helper's half alone, as zonecloakd composes its answers (`TunnelGuard.statusAnswer`,
        // after the third review; on main a `.status` answer counted as naming the apply): a
        // `.status` answer and the heartbeat after it say nothing; a submission that arrives after
        // a heartbeat's naming answer but before the next heartbeat is not counted (what the
        // agent's extra heartbeat is for).
        let report = AgentReport(version: "0.4.6", exit: .unconfirmed)
        var status = HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:],
                                  cannotHide: [])
        status.tunnelGuardApplied = t0
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        _ = TunnelGuard.statusAnswer(status, to: .status, &memory)
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.unchanged)), "a .status answer named nothing")
        _ = TunnelGuard.statusAnswer(status, to: .heartbeat(report), &memory)
        XCTAssertFalse(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.unchanged)))
        TunnelGuard.noteHeartbeat(&memory)
        XCTAssertTrue(TunnelGuard.submissionConfirms(memory, verdict: .refuse(.unchanged)))
    }

    // MARK: 2. An agent that cannot read the apply

    private func ready(loaded: TunnelGuardLoaded = TunnelGuardLoaded(interfaces: [], nodes: [])) -> TunnelGuardReading {
        TunnelGuardReading(pfEnabled: true, loaded: loaded, tokens: ["11"], mainReachesAnchor: true)
    }

    private func input(agentReads: Bool, reading: TunnelGuardReading? = nil, entry: TunnelGuardEntry? = nil, nodes: [IPAddress]? = nil,
                       confirmation: TunnelGuardConfirmation = .notWaiting, holding: Bool = false) -> TunnelGuardInput {
        TunnelGuardInput(now: t0, wanted: true, protectionEnabled: true, tunnelCarriesDefault: true, interfaces: ["en0"],
                         nodes: nodes ?? [node4], dnsSafe: true, reading: reading ?? ready(), entry: entry, holding: holding,
                         confirmation: confirmation, agentReadsApply: agentReads)
    }

    func testTheGuardWaitsForAnAgentThatCannotReadTheApply() {
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: true)), .apply(interfaces: ["en0"], nodes: [node4], enable: true))
        // An agent of 0.4.5 (or none said its version yet): nothing could confirm the apply.
        let waits = TunnelGuard.decide(input(agentReads: false))
        XCTAssertEqual(waits, .wait(.agentCannotConfirm))
        XCTAssertEqual(TunnelGuard.waitReason(waits), .agentCannotConfirm)
        XCTAssertEqual(TunnelGuard.status(waits, wanted: true, failures: 0), .pending)
        // Rules a confirmed apply loaded stay in effect.
        let entry = TunnelGuardEntry(token: "11", interfaces: ["en0"], nodes: [node4], at: t0)
        let standing = ready(loaded: TunnelGuardLoaded(interfaces: ["en0"], nodes: [node4]))
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: false, reading: standing, entry: entry)), .inEffect)
        // Rules that would need loading again (another node) are taken back, not left standing
        // for the old node.
        let other = IPAddress("198.51.100.10")!
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: false, reading: standing, entry: entry, nodes: [other])),
                       .restore(.agentCannotConfirm))
        XCTAssertEqual(TunnelGuard.waitReason(.restore(.agentCannotConfirm)), .agentCannotConfirm)
        // A hold is still said as a hold.
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: false, holding: true)), .wait(.holding))
        // A window that ran out while the agent could not read the apply failed nothing.
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: false, reading: standing, entry: entry, confirmation: .failed)),
                       .restore(.agentCannotConfirm))
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: true, reading: standing, entry: entry, confirmation: .failed)),
                       .restore(.notConfirmed))
    }

    func testOnlyAnUnconfirmedApplyIsCountedAsAFailure() {
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        TunnelGuard.noteDecided(.restore(.agentCannotConfirm), &memory, now: t0 + 91)
        XCTAssertEqual(memory.failures, 0)
        XCTAssertNil(memory.appliedAt, "the window is over")
        XCTAssertFalse(TunnelGuard.holding(memory, now: t0 + 92))
        TunnelGuard.noteApplied(&memory, now: t0 + 100)
        for decision in [TunnelGuardDecision.inEffect, .wait(.agentCannotConfirm), .restore(.tunnelDown), .restore(.paused)] {
            TunnelGuard.noteDecided(decision, &memory, now: t0 + 120)
            XCTAssertEqual(memory.appliedAt, t0 + 100, "\(decision)")
        }
        TunnelGuard.noteDecided(.restore(.notConfirmed), &memory, now: t0 + 190)
        XCTAssertEqual(memory.failures, 1)
        XCTAssertTrue(TunnelGuard.holding(memory, now: t0 + 191))
    }

    func testTheWindowSaysTheGuardIsToComeWhileTheAgentCannotConfirm() {
        XCTAssertTrue(TunnelGuardWait.allCases.contains(.agentCannotConfirm))
        XCTAssertEqual(TunnelGuardWait(rawValue: "agentCannotConfirm"), .agentCannotConfirm)
    }

    // MARK: 3. Off and on again forgets a failure, with nothing on record

    func testFailedThenOffWithNothingOnRecordThenOnAgainApplies() {
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        TunnelGuard.noteDecided(.restore(.notConfirmed), &memory, now: t0 + 90)
        XCTAssertTrue(TunnelGuard.holding(memory, now: t0 + 100))
        // Turned off: the helper's look has nothing on record to take back, and forgets anyway
        // (`TunnelGuard.noteLook`, zonecloakd's first step of every look, after the third review;
        // z3_priv_tunnel_guard step (c) covers the helper's call on a Mac).
        TunnelGuard.noteLook(&memory, wanted: false)
        XCTAssertFalse(TunnelGuard.holding(memory, now: t0 + 101))
        XCTAssertEqual(TunnelGuard.decide(input(agentReads: true, holding: TunnelGuard.holding(memory, now: t0 + 101))),
                       .apply(interfaces: ["en0"], nodes: [node4], enable: true))
    }

    // MARK: 4. Deadlines, not a fixed time per tool

    /// A clock the tools move on: each runs for its whole limit (the worst case).
    private final class Clock {
        var now: Double = 100
    }

    private func worstCase(_ limit: ToolLimit, clock: Clock, tools: Int) -> (ran: Int, end: Double) {
        var ran = 0
        for _ in 0..<tools {
            guard let t = limit.next() else { break }
            XCTAssertGreaterThan(t, 0)
            clock.now += t
            ran += 1
        }
        return (ran, clock.now)
    }

    func testAFixedLimitGivesEveryToolTheSameTime() {
        let limit = ToolLimit.fixed(20)
        XCTAssertEqual(limit.next(), 20)
        XCTAssertEqual(limit.next(), 20)
    }

    func testTheStopsTakeBackEndsWithinItsBudgetWhateverAnItemRuns() {
        // launchd kills about 20 s after its SIGTERM: the budget and the last tool's kill end before.
        XCTAssertLessThan(StopTakeBack.budget + ToolLimit.killGrace, 20)
        // The Wi-Fi item with two interfaces: the ports, two powers, two writes, the ports and two
        // powers again; every networksetup hangs until killed.
        let clock = Clock()
        let start = clock.now
        let limit = StopTakeBack.limit(start: start) { clock.now }
        XCTAssertEqual(limit.next(), 5, "at most five seconds a tool")
        let wifi = worstCase(limit, clock: clock, tools: 9)
        XCTAssertLessThanOrEqual(wifi.end - start, StopTakeBack.budget)
        XCTAssertLessThan(wifi.ran, 9, "the rest is skipped")
        // Every item after it: nothing is started.
        XCTAssertNil(limit.next())
        // Time spent before the take-back (the thaw, the DNS restore, the guard's flush) counts.
        let late = Clock()
        let early = StopTakeBack.limit(start: late.now) { late.now }
        late.now += 10
        XCTAssertEqual(early.next() ?? -1, 2, accuracy: 1e-9)
        late.now += 1.5
        XCTAssertNil(early.next(), "less than a second left is not worth a tool")
        // A clock that is not a time: nothing runs.
        let broken = StopTakeBack.limit(start: .nan) { 0 }
        XCTAssertNil(broken.next())
        let backwards = Clock()
        let skewed = StopTakeBack.limit(start: backwards.now + 3) { backwards.now }
        XCTAssertEqual(skewed.next(), 5, "a clock read before the start counts from it")
    }

    func testPfsLockedWritesEndBeforeTheStopStopsWaitingForTheLock() {
        // The stop waits for the write lock longer than the locked writes can take, the last
        // tool's kill included: no pfctl the apply started can commit after the stop's flush.
        XCTAssertLessThan(TunnelGuard.lockedSection + ToolLimit.killGrace, TunnelGuard.stopLockWait)
        XCTAssertLessThan(TunnelGuard.stopLockWait, StopTakeBack.budget)
        let clock = Clock()
        let start = clock.now
        let limit = TunnelGuard.lockedLimit { clock.now }
        // pfctl -E, then the load (or a restore's flush, references and two releases), each hanging.
        let run = worstCase(limit, clock: clock, tools: 5)
        XCTAssertLessThanOrEqual(run.end - start, TunnelGuard.lockedSection + 1e-9)
        XCTAssertGreaterThanOrEqual(run.ran, 1)
        XCTAssertNil(limit.next())
    }

    // MARK: 5. admin pause-tunnel-guard with no helper running

    func testThePauseSaysWhenNoHelperRan() {
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 5, ok: true, helperRunning: true), "tunnel guard paused")
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 0, ok: true, helperRunning: true), "tunnel guard pause ended")
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 5, ok: true, helperRunning: false),
                       "no helper is running: the pause is on record for its next start (nothing was loaded to take back)")
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 0, ok: true, helperRunning: false),
                       "no helper is running: the pause's end is on record for its next start")
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 5, ok: false, helperRunning: true), "refused (see the helper's log)")
        XCTAssertEqual(HelperAdminCommand.pauseReply(minutes: 0, ok: false, helperRunning: false), "refused (see the helper's log)")
    }
}
