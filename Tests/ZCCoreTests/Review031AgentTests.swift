import XCTest
@testable import ZCCore

/// The 0.3.1 review's findings on the agent and its window (LOCK-2 to LOCK-7, WINDOW-3, WINDOW-7).
/// The window and the menu are redrawn only when the agent says `.changed`: every step that
/// appears here is checked twice, that it appears and that `.changed` is said when it does.
final class Review031AgentTests: XCTestCase {

    private func froze(_ sim: AgentSim) -> Bool {
        sim.actions.contains { if case .freezeOwn = $0 { return true } else { return false } }
    }

    /// When `.changed` was last said, by awake time.
    private func lastChange(_ sim: AgentSim) -> Double? {
        sim.log.last { $0.action == .changed }?.at
    }

    /// Runs step by step until `advice` is among the snapshot's (at most `limit` steps). The log
    /// is cleared at the last moment the advice was not there, so that what it holds afterwards is
    /// what the step with the advice (and nothing before it) produced.
    @discardableResult
    private func run(_ sim: AgentSim, until advice: Advice, limit: Int = 240, step: Double = 1) -> Bool {
        for _ in 0..<limit {
            if sim.agent.snapshot(at: sim.time).whatToDo.contains(advice) { return true }
            sim.clear()
            sim.advance(step)
        }
        return sim.agent.snapshot(at: sim.time).whatToDo.contains(advice)
    }

    // MARK: - LOCK-2, WINDOW-3: the window is told

    /// The located exit, refused again: "choose a node in another region" is the way out, and an
    /// open window has to be told when it appears and when it goes.
    func testTheWindowIsToldWhenTheExitNotTakenStepAppearsAndWhenItGoes() {
        let sim = AgentSim()
        sim.composesExit = false
        sim.submissionReply = .refused
        sim.runUntilConfirmed()
        sim.advance(5)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        XCTAssertTrue(run(sim, until: .exitNotTaken, limit: 60), "the step appears once the exit sent again was refused")
        XCTAssertTrue(sim.actions.contains(.changed), "the step appeared and nothing told the window: an open Overview keeps showing none")
        // The helper takes the exit after all: the step goes, and the window is told again.
        sim.clear()
        sim.status.exit = .confirmed("Asia/Tokyo")
        sim.advance(6)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        XCTAssertTrue(sim.actions.contains(.changed))
    }

    /// A helper that never answers, and nothing to freeze: at the limit the window turns from
    /// "waiting for the system helper" to "it does not answer", with the Login Items step. No
    /// other fact changes at that moment, so the agent has to wake for it and say so.
    func testTheWindowIsToldWhenAHelperThatNeverAnsweredCountsAsSilent() {
        let sim = AgentSim(apps: []) { $0.helperAnswers = false }
        sim.advance(14.9)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).helperLongSilent)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.enableHelperInLoginItems))
        sim.clear()
        sim.advance(0.2)
        let view = sim.agent.snapshot(at: sim.time)
        XCTAssertTrue(view.helperLongSilent)
        XCTAssertTrue(view.whatToDo.contains(.enableHelperInLoginItems))
        XCTAssertTrue(sim.actions.contains(.changed), "the Login Items step appeared at the limit and nothing told the window")
        XCTAssertEqual(lastChange(sim) ?? -1, ProtectionSnapshot.helperSilenceLimit, accuracy: 0.01, "on time, not at the next heartbeat")
    }

    /// The same for a helper that answered and then stopped, with nothing to freeze: "protected"
    /// must not stay on an open window once nobody answers.
    func testTheWindowIsToldWhenAHelperThatAnsweredFallsSilent() {
        let sim = AgentSim(apps: [])
        sim.advance(6)
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).helperReachable)
        sim.helperAnswers = false
        sim.advance(8)
        sim.clear()
        sim.advance(12)
        let view = sim.agent.snapshot(at: sim.time)
        XCTAssertFalse(view.helperReachable)
        XCTAssertTrue(view.whatToDo.contains(.enableHelperInLoginItems))
        XCTAssertTrue(sim.actions.contains(.changed), "the helper stopped answering and nothing told the window")
    }

    /// Processes an earlier run stopped are held from the start: the moment the silence reaches
    /// the limit is still the moment the window changes.
    func testTheWindowIsToldOnTimeWhileAnEarlierRunsFreezeIsHeld() {
        let sim = AgentSim(apps: [], ownFrozen: true) { $0.helperAnswers = false }
        sim.advance(14.9)
        sim.clear()
        sim.advance(0.2)
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).whatToDo.contains(.enableHelperInLoginItems))
        XCTAssertEqual(lastChange(sim) ?? -1, ProtectionSnapshot.helperSilenceLimit, accuracy: 0.01)
    }

    // MARK: - LOCK-6: only a refusal is a refusal

    /// A helper that restarted has merely forgotten the exit: sending it again settles that, and
    /// nothing was refused. "Choose a node in another region" must not show meanwhile.
    func testAHelperThatRestartedIsNotTakenForOneThatRefuses() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(60)
        XCTAssertEqual(sim.status.exit, .confirmed("Asia/Tokyo"))
        // It restarts and says unconfirmed until it hears of the exit again, which it then takes.
        sim.composesExit = false
        sim.status.exit = .unconfirmed
        sim.clear()
        var said = 0
        for _ in 0..<600 {
            sim.advance(0.01)
            if sim.agent.exitNotTaken(at: sim.time) || sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken) { said += 1 }
            if sim.submissions.count == 1 { sim.composesExit = true }
        }
        XCTAssertEqual(sim.submissions.count, 1, "sent again once")
        XCTAssertEqual(said, 0, "the step showed for \(said) hundredths of a second after a mere restart")
    }

    /// The exit sent again is "not taken" from the helper's refusal on, not from the sending.
    func testAnExitSentAgainIsNotTakenOnlyOnceTheHelperRefusedIt() {
        let sim = AgentSim()
        sim.composesExit = false
        sim.submissionReply = .refused
        sim.runUntilConfirmed()
        sim.advance(1)
        sim.clear()
        // To the moment the exit goes out again.
        for _ in 0..<4000 where sim.submissions.isEmpty { sim.advance(0.01) }
        guard let sentAgain = sim.submissions.first?.at else { return XCTFail("not sent again") }
        // The fake helper answers 0.05 s later.
        sim.advance(max(0, sentAgain + 0.03 - sim.mono))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time), "sent, not answered yet")
        sim.advance(0.04)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time), "refused")
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
    }

    /// An exit sent again that the helper did not answer at all was not refused.
    func testAnExitSentAgainThatNobodyAnsweredIsNotARefusal() {
        let sim = AgentSim()
        sim.composesExit = false
        sim.submissionReply = .refused
        sim.runUntilConfirmed()
        guard let first = sim.submissions.first?.at else { return XCTFail("nothing submitted") }
        sim.advance(first + 29 - sim.mono)
        // The helper is busy for a moment: the exit sent again at thirty seconds gets no answer.
        sim.helperAnswers = false
        sim.advance(4.5)
        XCTAssertEqual(sim.submissions.count, 2)
        XCTAssertTrue(sim.agent.helperReachable(at: sim.time))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time), "no answer is no refusal")
        // It answers again, and refuses the next sending: now it is one.
        sim.helperAnswers = true
        sim.advance(40)
        XCTAssertGreaterThanOrEqual(sim.submissions.count, 3)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time))
    }

    /// A refusal counts for as long as sending again is wanted. Once the helper took an exit, an
    /// old refusal says nothing about the next time it asks.
    func testRefusalsAreForgottenOnceTheHelperTookTheExit() {
        let sim = AgentSim()
        sim.composesExit = false
        sim.submissionReply = .refused
        sim.runUntilConfirmed()
        sim.advance(40)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time))
        // Taken after all (the client could be read: the check was seen to go through a node).
        sim.submissionReply = .accepted
        sim.status.exit = .confirmed("Asia/Tokyo")
        sim.advance(60)
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time))
        // Later the helper restarts and is sent the exit again, which it takes.
        sim.status.exit = .unconfirmed
        sim.clear()
        var said = 0
        for _ in 0..<600 {
            sim.advance(0.01)
            if sim.agent.exitNotTaken(at: sim.time) { said += 1 }
            if sim.submissions.count == 1 { sim.status.exit = .confirmed("Asia/Tokyo") }
        }
        XCTAssertEqual(said, 0)
    }

    // MARK: - LOCK-4: an exit that keeps moving

    /// GLOBAL on a group that spreads connections over two nodes: the echo and its recheck see
    /// two addresses at every check, for good. One such check is a passing thing and has no step;
    /// from the second in a row the window says to choose one node, and is told.
    func testAnExitThatMovesAtEveryCheckGetsTheStepToChooseOneNode() {
        let sim = AgentSim()
        sim.exitAddresses = ["203.0.113.7", "203.0.113.8"]
        // The first check that ends "moved".
        for _ in 0..<60 where sim.agent.exit.status != .failed(.exitMoved) { sim.advance(1) }
        XCTAssertEqual(sim.agent.exit.status, .failed(.exitMoved))
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.pinOneNode), "once: the next check may settle it")
        XCTAssertTrue(run(sim, until: .pinOneNode, limit: 90, step: 0.5), "a frozen Overview with nothing to do is a dead end")
        XCTAssertEqual(sim.agent.exit.status, .failed(.exitMoved))
        XCTAssertTrue(sim.actions.contains(.changed), "the step appeared and nothing told the window")
        // One node is chosen: the exit holds still, is located, and the step goes.
        sim.exitAddresses = []
        sim.clear()
        sim.runUntilConfirmed()
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.pinOneNode))
        XCTAssertTrue(sim.actions.contains(.changed))
    }

    /// The snapshot's rule on its own: the step is for an exit that keeps moving, and only while
    /// the last check ended that way.
    func testTheStepIsForAnExitThatKeepsMovingOnly() {
        var record = HelperRecord()
        record.acceptedZone = "Asia/Tokyo"
        let frozen = HelperStatus(record: record, lock: LockState(frozen: true, reasons: [.exitUnconfirmed], since: 0), exit: .unconfirmed,
                                  fixes: [:], cannotHide: [])
        func advice(_ exit: ExitFollowStatus, keepsMoving: Bool) -> [Advice] {
            ProtectionSnapshot(helper: frozen, client: nil, exit: exit, dnsFakeIP: true, helperSilentFor: 0, agentIsLoginItem: true,
                               exitKeepsMoving: keepsMoving).whatToDo
        }
        XCTAssertEqual(advice(.failed(.exitMoved), keepsMoving: false), [], "once: the next check settles it")
        XCTAssertEqual(advice(.failed(.exitMoved), keepsMoving: true), [.pinOneNode])
        // Stale word about an exit that is being measured anew, or was located: no step.
        XCTAssertEqual(advice(.unconfirmed, keepsMoving: true), [])
        XCTAssertEqual(advice(.confirmed("Asia/Tokyo"), keepsMoving: true), [])
        // Protection off: nothing is frozen for it.
        record.enabled = false
        let off = HelperStatus(record: record, lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
        XCTAssertEqual(ProtectionSnapshot(helper: off, client: nil, exit: .failed(.exitMoved), dnsFakeIP: true, helperSilentFor: 0,
                                          agentIsLoginItem: true, exitKeepsMoving: true).whatToDo, [])
    }

    // MARK: - LOCK-5, WINDOW-7: a copy that is not installed freezes nothing

    /// The list of an earlier installation is still in the agent's file; the helper is not
    /// installed. The window says this copy freezes nothing: the agent must not decide otherwise.
    func testACopyThatIsNotInstalledDoesNotStandInForAHelper() {
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari], enabled: true)) { sim in
            sim.helperAnswers = false
            XCTAssertEqual(sim.agent.note(helperInstalled: false, at: sim.time), [])
        }
        sim.advance(120)
        XCTAssertFalse(froze(sim), "froze the apps while the window says this copy can freeze nothing")
        XCTAssertEqual(sim.agent.ownFreeze, .none)
        // The agent's own word reaches the snapshot without the caller repeating it.
        let view = sim.agent.snapshot(at: sim.time)
        XCTAssertEqual(view.helperInstalled, false)
        XCTAssertFalse(view.frozen)
        XCTAssertEqual(view.whatToDo, [.install])
    }

    /// Not looked yet is not "not installed": the agent stands in as before (fail closed).
    func testAnAgentThatWasNotToldStandsInAsBefore() {
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari])) { $0.helperAnswers = false }
        XCTAssertNil(sim.agent.helperInstalled)
        sim.advance(16)
        XCTAssertTrue(sim.actions.contains(.freezeOwn([AgentSim.safari])))
        // And so does one that was told the helper is installed.
        let installed = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari])) { sim in
            sim.helperAnswers = false
            XCTAssertEqual(sim.agent.note(helperInstalled: true, at: sim.time), [])
        }
        installed.advance(16)
        XCTAssertTrue(installed.actions.contains(.freezeOwn([AgentSim.safari])))
    }

    /// The helper is found missing while the agent stands in for it: what the agent stopped goes
    /// on at once, the install step shows, and the window is told. Found again and still silent,
    /// the agent stands in again.
    func testAFreezeOfTheAgentsOwnEndsWhenTheHelperIsFoundMissing() {
        let sim = AgentSim()
        XCTAssertEqual(sim.agent.note(helperInstalled: true, at: sim.time), [])
        sim.advance(5)
        sim.helperAnswers = false
        sim.advance(20)
        XCTAssertEqual(sim.agent.ownFreeze, .frozen)
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).agentFreezes)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.install))
        sim.clear()
        XCTAssertEqual(sim.agent.note(helperInstalled: false, at: sim.time), [.thawOwn], "at once, not at the next step")
        XCTAssertEqual(sim.agent.ownFreeze, .none)
        let view = sim.agent.snapshot(at: sim.time)
        XCTAssertFalse(view.frozen)
        XCTAssertEqual(view.whatToDo, [.install])
        // The agent's next step tells the window, and freezes nothing for as long as this lasts.
        sim.advance(60)
        XCTAssertTrue(sim.actions.contains(.changed), "the install step appeared and nothing told the window")
        XCTAssertFalse(froze(sim))
        // Installed again while the helper is still silent.
        XCTAssertEqual(sim.agent.note(helperInstalled: true, at: sim.time), [.freezeOwn([AgentSim.safari])])
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).agentFreezes)
    }

    /// Processes an earlier run stopped, and no helper installed now: let go the moment the agent
    /// is told, before its first step.
    func testWhatAnEarlierRunStoppedGoesOnWhenTheCopyIsNotInstalled() {
        var early: [ProtectionAgentAction] = []
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]), ownFrozen: true) { sim in
            sim.helperAnswers = false
            early = sim.agent.note(helperInstalled: false, at: sim.time)
        }
        XCTAssertEqual(early, [.thawOwn])
        sim.advance(60)
        XCTAssertFalse(froze(sim))
        XCTAssertFalse(sim.actions.contains(.thawOwn), "once")
    }

    // MARK: - LOCK-7: a session that ends

    /// While the session ends the helper's lock is suspended: not frozen, no reason, and nothing
    /// verified. That is not "protected", in the window or in `status --json`.
    func testASessionThatEndsIsNotProtected() {
        var record = HelperRecord()
        record.protectedApps = [AgentSim.safari]
        record.acceptedZone = "Asia/Tokyo"
        let ending = HelperStatus(record: record, lock: LockState(frozen: false, since: 0), exit: .confirmed("Asia/Tokyo"), fixes: [:],
                                  cannotHide: [], sessionEnding: true)
        let view = ProtectionSnapshot(helper: ending, client: nil, exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: 0,
                                      helperInstalled: true)
        XCTAssertTrue(view.sessionEnding)
        XCTAssertFalse(view.frozen)
        XCTAssertFalse(view.isProtected)
        XCTAssertFalse("\(view)".contains("(protected"), "\(view)")
        let report = AgentStatusReport(version: "0.3.1", snapshot: view, client: nil, dnsFakeIP: true, protectedApps: 1, restart: 0)
        XCTAssertTrue(report.sessionEnding)
        XCTAssertFalse(report.isProtected)
        // The session goes on: protected again.
        let going = HelperStatus(record: record, lock: LockState(frozen: false, since: 0), exit: .confirmed("Asia/Tokyo"), fixes: [:],
                                 cannotHide: [])
        XCTAssertTrue(ProtectionSnapshot(helper: going, client: nil, exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: 0,
                                         helperInstalled: true).isProtected)
    }

    /// The agent tells the window when the helper's word on the session changes.
    func testTheWindowIsToldWhenTheSessionStartsEnding() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(6)
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).isProtected)
        sim.clear()
        sim.status.sessionEnding = true
        sim.advance(6)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).isProtected)
        XCTAssertTrue(sim.actions.contains(.changed))
    }
}
