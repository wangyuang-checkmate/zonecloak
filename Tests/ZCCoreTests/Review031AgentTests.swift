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
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
        sim.runUntilConfirmed()
        sim.advance(5)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        XCTAssertTrue(run(sim, until: .exitNotTaken, limit: 60), "the step appears once the exit sent again was refused")
        XCTAssertTrue(sim.actions.contains(.changed), "the step appeared and nothing told the window: an open Overview keeps showing none")
        XCTAssertEqual(sim.drawn.last?.advice.contains(.exitNotTaken), true, "the window was redrawn with the step")
        // A node in another region is chosen: the step goes, and the window is told again.
        sim.clear()
        sim.chooseANodeInLondon()
        sim.advance(3)
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        XCTAssertTrue(sim.actions.contains(.changed))
        XCTAssertEqual(sim.drawn.last?.advice.contains(.exitNotTaken), false)
        // And the helper takes that exit.
        sim.runUntilTheHelperConfirms("Europe/London")
        XCTAssertEqual(sim.status.exit, .confirmed("Europe/London"))
        XCTAssertFalse(sim.drawn.contains { $0.advice.contains(.exitNotTaken) })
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

    /// Watches the agent for `seconds`, a hundredth at a time: for how many of them the step
    /// showed, in the agent's own word or in the snapshot's advice.
    private func hundredthsWithTheStep(_ sim: AgentSim, seconds: Double) -> Int {
        var said = 0
        for _ in 0..<Int(seconds * 100) {
            sim.advance(0.01)
            if sim.agent.exitNotTaken(at: sim.time) || sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken) { said += 1 }
        }
        return said
    }

    /// A helper that restarted has merely forgotten the exit: sending it again settles that, and
    /// nothing was refused. "Choose a node in another region" must not show meanwhile. The helper
    /// answers "refused" all the same: its record still holds the accepted zone, the exit sent
    /// again changes nothing, and it never tells the agent why (`HelperVerdict.reply`). Only its
    /// next status says that the exit counts (second review round).
    func testAHelperThatRestartedIsNotTakenForOneThatRefuses() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(60)
        XCTAssertEqual(sim.status.exit, .confirmed("Asia/Tokyo"))
        sim.restartHelper()
        sim.clear()
        let said = hundredthsWithTheStep(sim, seconds: 8)
        XCTAssertEqual(sim.submissions.count, 1, "sent again once")
        XCTAssertEqual(sim.helperVerdict, .refuse(.unchanged), "answered as the real helper answers for the zone in effect")
        XCTAssertEqual(said, 0, "the step showed for \(said) hundredths of a second after a mere restart")
        XCTAssertFalse(sim.drawn.contains { $0.advice.contains(.exitNotTaken) }, "the window was drawn with the step")
        XCTAssertEqual(sim.status.exit, .confirmed("Asia/Tokyo"), "and the helper counts the exit again")
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).isProtected)
    }

    /// The same after a session that ended and went on, a wake and a change of the network. The
    /// agent says unconfirmed through each, so the helper does; the moment the agent has measured
    /// the exit again, the helper's last status still says unconfirmed and the exit goes out
    /// again, to a helper that has counted it all along and answers "refused" (unchanged). And
    /// under an administrator's zone, where the helper refuses every exit ("manual zone") and
    /// counts it all the same. No window is drawn with the step, at any moment.
    func testNoStepIsDrawnAfterARestartAResumedSessionOrUnderAManualZone() {
        var said = 0
        for event in [ProtectionAgentEvent.sessionEnding, .woke, .networkChanged] {
            let sim = AgentSim()
            sim.runUntilConfirmed()
            sim.advance(60)
            sim.send(event)
            XCTAssertEqual(sim.agent.exit.status, .unconfirmed, "\(event): nothing is vouched for")
            if event == .sessionEnding {
                sim.advance(20)
                XCTAssertTrue(sim.status.sessionEnding)
                sim.clear()
                sim.send(.sessionResumed)
            } else {
                sim.clear()
            }
            said = hundredthsWithTheStep(sim, seconds: 45)
            XCTAssertEqual(sim.agent.exit.status, .confirmed("Asia/Tokyo"), "\(event): measured again")
            XCTAssertEqual(sim.submissions.count, 1, "\(event): sent again once")
            XCTAssertEqual(sim.helperVerdict, .refuse(.unchanged), "\(event)")
            XCTAssertEqual(said, 0, "\(event): the step showed for \(said) hundredths of a second")
            XCTAssertFalse(sim.drawn.contains { $0.advice.contains(.exitNotTaken) }, "\(event): the window was drawn with the step")
            XCTAssertEqual(sim.status.exit, .confirmed("Asia/Tokyo"), "\(event)")
        }

        // An administrator's zone, which is not the exit's.
        let manual = AgentSim { sim in
            sim.status.following = .manual
            sim.status.acceptedZone = "Europe/Paris"
        }
        manual.runUntilConfirmed()
        manual.advance(60)
        XCTAssertEqual(manual.helperVerdict, .refuse(.manualZone))
        XCTAssertEqual(manual.status.exit, .confirmed("Asia/Tokyo"), "under a manual zone the located exit counts")
        XCTAssertFalse(manual.drawn.contains { $0.advice.contains(.exitNotTaken) })
        manual.restartHelper()
        manual.clear()
        said = hundredthsWithTheStep(manual, seconds: 8)
        XCTAssertEqual(manual.submissions.count, 1)
        XCTAssertEqual(manual.helperVerdict, .refuse(.manualZone))
        XCTAssertEqual(said, 0, "a manual zone: the step showed for \(said) hundredths of a second")
        XCTAssertFalse(manual.drawn.contains { $0.advice.contains(.exitNotTaken) })
        XCTAssertEqual(manual.status.exit, .confirmed("Asia/Tokyo"))
        XCTAssertEqual(manual.status.acceptedZone, "Europe/Paris")
    }

    /// The helper's "refused" to the exit sent again says nothing by itself: it gives that answer
    /// for an exit it counts too. The exit is "not taken" once a status the agent asked for after
    /// that answer still says unconfirmed.
    func testAnExitSentAgainIsNotTakenOnlyOnceAStatusSaysSo() {
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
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
        XCTAssertEqual(sim.helperVerdict, .refuse(.homeZone))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time), "answered refused, as an exit that counts is answered too")
        XCTAssertEqual(sim.heartbeats.last?.at ?? -1, sentAgain + 0.05, accuracy: 0.001, "the agent asks for the helper's word at once")
        XCTAssertFalse(sim.drawn.contains { $0.advice.contains(.exitNotTaken) })
        // The status that answers that heartbeat: still unconfirmed.
        sim.advance(0.05)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time), "refused, and the helper's status says so")
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        XCTAssertEqual(sim.drawn.last?.advice.contains(.exitNotTaken), true, "the window is told")
        XCTAssertEqual(sim.drawn.last?.at ?? -1, sentAgain + 0.1, accuracy: 0.001)
    }

    /// A status the agent asked for before the helper answered "refused" may be from before the
    /// helper looked at the exit: it does not count, whatever it says. Here a restarted helper is
    /// slow to answer heartbeats, and one is under way when the exit goes out again.
    func testAStatusAskedForBeforeTheRefusalDoesNotCount() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        guard let first = sim.submissions.first?.at else { return XCTFail("nothing submitted") }
        sim.advance(1)
        sim.heartbeatLatency = 3
        sim.restartHelper()
        sim.clear()
        var said = 0
        // The exit goes out again thirty seconds after it first did.
        for _ in 0..<4000 where sim.submissions.isEmpty {
            sim.advance(0.01)
            if sim.agent.exitNotTaken(at: sim.time) { said += 1 }
        }
        guard let again = sim.submissions.first?.at else { return XCTFail("not sent again") }
        XCTAssertEqual(again, first + 30, accuracy: 0.02)
        guard let under = sim.heartbeats.last(where: { $0.at < again }) else { return XCTFail("no heartbeat before the exit was sent again") }
        XCTAssertGreaterThan(under.at + sim.heartbeatLatency, again + 0.06,
                             "the test needs a heartbeat under way when the helper answers the exit: retime it")
        // Its status, composed before the helper heard of the exit again, says unconfirmed and
        // arrives after the "refused".
        said += hundredthsWithTheStep(sim, seconds: 12)
        XCTAssertEqual(said, 0, "a status from before the helper's answer was taken for its word on the exit")
        XCTAssertFalse(sim.drawn.contains { $0.advice.contains(.exitNotTaken) })
        XCTAssertEqual(sim.submissions.count, 1)
        XCTAssertEqual(sim.status.exit, .confirmed("Asia/Tokyo"))
    }

    /// The heartbeat that asks for the helper's word gets no answer: the next one that is
    /// answered decides.
    func testAHeartbeatThatFailsAfterTheRefusalIsAskedAgain() {
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
        sim.runUntilConfirmed()
        sim.advance(1)
        sim.clear()
        for _ in 0..<4000 where sim.submissions.isEmpty { sim.advance(0.01) }
        guard let sentAgain = sim.submissions.first?.at else { return XCTFail("not sent again") }
        // The "refused" is on its way; the heartbeat that follows it is lost.
        sim.advance(max(0, sentAgain + 0.03 - sim.mono))
        sim.helperAnswers = false
        sim.advance(3.5)
        XCTAssertTrue(sim.agent.helperReachable(at: sim.time))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time), "nobody said the exit is still unconfirmed")
        sim.helperAnswers = true
        sim.advance(6)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time))
        XCTAssertEqual(sim.drawn.last?.advice.contains(.exitNotTaken), true)
    }

    /// The rule on its own: a "refused" counts once a status says so that answers a heartbeat
    /// sent after it, and for nothing else.
    func testARefusedAnswerCountsOnlyByAStatusAskedForAfterIt() {
        var check = RefusalCheck.none
        // Nothing refused: no heartbeat settles anything.
        check.noteHeartbeatSent()
        XCTAssertFalse(check.heartbeatSettled(status: true, stillWanted: true))
        XCTAssertEqual(check, .none)
        // Refused while a heartbeat is under way: that one's status does not count.
        check.noteRefused()
        XCTAssertEqual(check, .refused)
        XCTAssertFalse(check.heartbeatSettled(status: true, stillWanted: true))
        XCTAssertEqual(check, .refused)
        // The next heartbeat asks. Lost, or answered with something that is no status: asked again.
        check.noteHeartbeatSent()
        XCTAssertEqual(check, .asked)
        XCTAssertFalse(check.heartbeatSettled(status: false, stillWanted: true))
        XCTAssertEqual(check, .refused)
        check.noteHeartbeatSent()
        // A second "refused" meanwhile changes nothing about the heartbeat under way.
        check.noteRefused()
        XCTAssertEqual(check, .asked)
        XCTAssertTrue(check.heartbeatSettled(status: true, stillWanted: true), "still unconfirmed: refused")
        XCTAssertEqual(check, .none)
        // The helper counts the exit after all: nothing was refused.
        check.noteRefused()
        check.noteHeartbeatSent()
        XCTAssertFalse(check.heartbeatSettled(status: true, stillWanted: false))
        XCTAssertEqual(check, .none)
    }

    /// An exit sent again that the helper did not answer at all was not refused.
    func testAnExitSentAgainThatNobodyAnsweredIsNotARefusal() {
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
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
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
        sim.runUntilConfirmed()
        sim.advance(40)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time))
        // A node in another region: that exit is taken.
        sim.chooseANodeInLondon()
        sim.runUntilTheHelperConfirms("Europe/London")
        XCTAssertEqual(sim.status.exit, .confirmed("Europe/London"))
        sim.advance(60)
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time))
        // Later the helper restarts and is sent the exit again, which it counts again.
        sim.restartHelper()
        sim.clear()
        let said = hundredthsWithTheStep(sim, seconds: 8)
        XCTAssertEqual(sim.submissions.count, 1)
        XCTAssertEqual(sim.helperVerdict, .refuse(.unchanged))
        XCTAssertEqual(said, 0)
        XCTAssertEqual(sim.status.exit, .confirmed("Europe/London"))
    }

    // MARK: - Second round: the install step reaches the window

    /// The agent is told the helper is not installed before its first step. Nothing else differs
    /// from what the window showed first, so `.changed` hangs on that one word being among what
    /// the agent compares (`Shown.helperInstalled`).
    func testTheWindowIsToldThatTheHelperIsNotInstalled() {
        let sim = AgentSim(apps: []) { sim in
            sim.helperAnswers = false
            XCTAssertEqual(sim.agent.note(helperInstalled: false, at: sim.time), [])
        }
        // One step: the first tick.
        XCTAssertEqual(sim.agent.snapshot(at: sim.time).whatToDo, [.install])
        XCTAssertTrue(sim.actions.contains(.changed), "the install step is there and nothing told the window")
        XCTAssertEqual(sim.drawn.map(\.advice), [[.install]])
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
