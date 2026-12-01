import XCTest
@testable import ZCCore

/// The exit the lock goes by (spec v2 §2.1, with the fast thaw of §2.4): the agent's report put
/// together with the helper's verdict and record. Each rule has its row here; the property test at
/// the end checks over random inputs what must never happen.
final class LockExitTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let berlin = "Europe/Berlin"
    private let t0: Timestamp = 1_800_000_000

    // MARK: Helpers

    private func record(accepted: ZoneID? = "Asia/Tokyo", following: HelperRecord.Following = .following) -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = accepted
        record.following = following
        return record
    }

    private func submission(_ zone: String = "Asia/Tokyo", evidence: ExitProposalSubmission.Evidence = .throughNode) -> ExitProposalSubmission {
        ExitProposalSubmission(ip: IPAddress("203.0.113.7")!, zone: zone, evidence: evidence)
    }

    private func global(_ epoch: Int = 3, tun: Bool? = true, mode: ClientMode = .global, endsDirect: Bool = false) -> ClientSummary {
        ClientSummary(status: .read, mode: mode, tunEnabled: tun, globalEndsDirect: endsDirect, nodeEpoch: epoch)
    }

    private func report(_ exit: ExitState, client: ClientSummary? = nil) -> AgentReport {
        AgentReport(version: "0.3.0", exit: exit, client: client)
    }

    private func evaluate(_ agent: AgentReport?, submission: ExitProposalSubmission? = nil, verdict: HelperVerdict? = nil,
                          record: HelperRecord? = nil, pair: ConfirmedPair? = nil, change: Timestamp? = nil,
                          at now: Timestamp? = nil) -> LockExit.Outcome {
        LockExit.evaluate(agent: agent, lastSubmission: submission, lastVerdict: verdict, record: record ?? self.record(),
                          confirmedPair: pair, lastChange: change, now: now ?? t0)
    }

    /// The pair confirmed an hour ago, the change ten seconds ago: the fast thaw's usual moment.
    private var oldPair: ConfirmedPair { ConfirmedPair(nodeEpoch: 3, zone: tokyo, at: t0 - 3_600) }

    private func thawed(_ agent: AgentReport, submission: ExitProposalSubmission? = nil, verdict: HelperVerdict? = nil,
                        record: HelperRecord? = nil, pair: ConfirmedPair? = nil, change: Timestamp? = nil,
                        at now: Timestamp? = nil) -> Bool {
        evaluate(agent, submission: submission, verdict: verdict, record: record, pair: pair ?? oldPair, change: change ?? t0 - 10,
                 at: now).basis == .fastThaw
    }

    // MARK: - The agent's report

    func testWithoutAReportTheExitIsUnconfirmed() {
        let outcome = evaluate(nil, submission: submission(), verdict: .accept(tokyo), pair: oldPair, change: t0 - 5)
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertEqual(outcome.basis, .noReport)
        XCTAssertEqual(outcome.pair, oldPair, "nothing contradicts the pair")
    }

    func testDirectUnstableAndStoppedFollowingPassThroughAndDropThePair() {
        for exit in [ExitState.direct, .unstable, .stoppedFollowing] {
            // Even with everything the fast thaw asks for.
            let outcome = evaluate(report(exit, client: global()), submission: submission(), verdict: .refuse(.unchanged), pair: oldPair,
                                   change: t0 - 5)
            XCTAssertEqual(outcome.exit, exit)
            XCTAssertEqual(outcome.basis, .agent)
            XCTAssertNil(outcome.pair, "\(exit): the exit was seen to be something else")
        }
    }

    func testAnUnconfirmedExitPassesThrough() {
        let outcome = evaluate(report(.unconfirmed, client: global()), submission: submission(), verdict: .accept(tokyo), pair: oldPair)
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertEqual(outcome.basis, .agent)
        XCTAssertEqual(outcome.pair, oldPair)
    }

    // MARK: - The helper's record and verdict

    func testFollowingStoppedInTheRecordWinsOverTheAgentsConfirmation() {
        let stopped = record(following: .stopped)
        let outcome = evaluate(report(.confirmed(tokyo), client: global()), submission: submission(), verdict: .refuse(.unchanged),
                               record: stopped)
        XCTAssertEqual(outcome.exit, .stoppedFollowing)
        XCTAssertEqual(outcome.basis, .followingStopped)
        XCTAssertNil(outcome.pair)
    }

    func testAConfirmedExitStaysConfirmedOnlyWithTheVerdictForThatExitAndTheAcceptedZone() {
        for verdict in [HelperVerdict.accept(tokyo), .refuse(.unchanged)] {
            let outcome = evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: verdict)
            XCTAssertEqual(outcome.exit, .confirmed(tokyo), "\(verdict)")
            XCTAssertEqual(outcome.basis, .verdict)
        }
        // The same zone under its other name, on either side.
        var calcutta = record(accepted: "Asia/Calcutta")
        XCTAssertEqual(evaluate(report(.confirmed("Asia/Kolkata")), submission: submission("Asia/Calcutta"), verdict: .refuse(.unchanged),
                                record: calcutta).exit, .confirmed("Asia/Kolkata"))
        // Taken, but the accepted zone has moved on since (an administrator, another exit).
        calcutta.acceptedZone = berlin
        XCTAssertEqual(evaluate(report(.confirmed("Asia/Kolkata")), submission: submission("Asia/Kolkata"), verdict: .accept("Asia/Kolkata"),
                                record: calcutta).exit, .unconfirmed)
        // No zone accepted at all.
        XCTAssertEqual(evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(.unchanged),
                                record: record(accepted: nil)).exit, .unconfirmed)
    }

    func testAVerdictOnAnotherExitSaysNothingAboutThisOne() {
        // The last submission was Berlin and was taken; the agent now confirms Tokyo, which the
        // helper never judged (it restarted, or missed the submission).
        let outcome = evaluate(report(.confirmed(tokyo)), submission: submission(berlin), verdict: .accept(berlin))
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertEqual(outcome.basis, .noVerdict)
        XCTAssertEqual(evaluate(report(.confirmed(tokyo))).basis, .noVerdict, "no submission at all")
    }

    /// The case the review found (refused-exit-thaws, 1): the echo left at home while the client
    /// could not be read, the agent located it and proposed it, the helper refused it. The system
    /// zone is still the accepted one, so nothing else would freeze.
    func testAHomeOrDirectRefusalMakesTheExitDirect() {
        for reason in [RefusalReason.homeNetwork, .evidenceDirect] {
            let outcome = evaluate(report(.confirmed(tokyo)), submission: submission(evidence: .unverified), verdict: .refuse(reason),
                                   pair: oldPair)
            XCTAssertEqual(outcome.exit, .direct, reason.rawValue)
            XCTAssertNil(outcome.pair)
        }
    }

    /// The review's case 2: the agent restarted and forgot its region changes; the helper did not.
    func testARefusalForTooManyRegionChangesMakesTheExitStoppedFollowing() {
        for reason in [RefusalReason.tooManyRegionChanges, .followingStopped] {
            XCTAssertEqual(evaluate(report(.confirmed(berlin)), submission: submission(berlin), verdict: .refuse(reason)).exit,
                           .stoppedFollowing, reason.rawValue)
        }
        // As it happens: two region changes within the hour in the helper's record.
        var helper = record(accepted: nil)
        helper.home = HomeFingerprint03(salt: "fixed-salt-for-tests-0001")
        let catalog = ZoneCatalog(names: [tokyo, berlin, "America/New_York"])
        XCTAssertEqual(HelperPolicy.consider(submission(tokyo), record: &helper, now: 0, catalog: catalog), .accept(tokyo))
        XCTAssertEqual(HelperPolicy.consider(submission(berlin), record: &helper, now: 10, catalog: catalog), .accept(berlin))
        let third = submission("America/New_York")
        let verdict = HelperPolicy.consider(third, record: &helper, now: 20, catalog: catalog)
        XCTAssertEqual(verdict, .refuse(.tooManyRegionChanges))
        XCTAssertEqual(LockExit.compose(agent: report(.confirmed("America/New_York")), lastSubmission: third, lastVerdict: verdict,
                                        record: helper, confirmedPair: nil, lastChange: nil, now: 30), .stoppedFollowing)
        // An administrator has the helper follow again. The daemon forgets the last submission and
        // its verdict then (Requests, manualZone): the exit is unconfirmed, the agent submits it
        // again, and it is judged afresh. Kept, the stale verdict would keep it stopped.
        XCTAssertEqual(HelperPolicy.manual(nil, record: &helper, now: 40, catalog: catalog), .following)
        XCTAssertEqual(LockExit.compose(agent: report(.confirmed("America/New_York")), lastSubmission: third, lastVerdict: verdict,
                                        record: helper, confirmedPair: nil, lastChange: nil, now: 41), .stoppedFollowing)
        XCTAssertEqual(LockExit.compose(agent: report(.confirmed("America/New_York")), lastSubmission: nil, lastVerdict: nil,
                                        record: helper, confirmedPair: nil, lastChange: nil, now: 41), .unconfirmed)
        XCTAssertEqual(HelperPolicy.consider(third, record: &helper, now: 50, catalog: catalog), .accept("America/New_York"))
    }

    func testEveryOtherRefusalLeavesTheExitUnconfirmed() {
        let others: [RefusalReason] = [.disabled, .invalidAddress, .invalidZone, .originalNotRecorded, .homeZone, .manualZone]
        XCTAssertEqual(Set(others + [.unchanged, .homeNetwork, .evidenceDirect, .followingStopped, .tooManyRegionChanges]),
                       Set(RefusalReason.allCases), "every reason has its row")
        for reason in others {
            let outcome = evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(reason), pair: oldPair)
            XCTAssertEqual(outcome.exit, .unconfirmed, reason.rawValue)
            XCTAssertEqual(outcome.basis, .verdict)
            XCTAssertEqual(outcome.pair, oldPair, "a passing refusal says nothing against the pair")
        }
    }

    func testAManualZoneCountsAsConfirmedButHomeIsStillDirect() {
        let manual = record(accepted: berlin, following: .manual)
        // The exit is in Tokyo, the administrator chose Berlin: the helper refuses the exit as
        // "manual zone", and the lock takes the exit as confirmed.
        for verdict in [HelperVerdict.refuse(.manualZone), .refuse(.unchanged), .accept(tokyo)] {
            let outcome = evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: verdict, record: manual)
            XCTAssertEqual(outcome.exit, .confirmed(tokyo), "\(verdict)")
            XCTAssertEqual(outcome.basis, .manualZone)
        }
        XCTAssertEqual(evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(.homeNetwork), record: manual).exit,
                       .direct)
        XCTAssertEqual(evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(.homeZone), record: manual).exit,
                       .unconfirmed)
        // Not for the agent's own unconfirmed, direct or unstable: those still freeze.
        XCTAssertEqual(evaluate(report(.unconfirmed), record: manual).exit, .unconfirmed)
        XCTAssertEqual(evaluate(report(.unstable), record: manual).exit, .unstable)
        // A manual-zone refusal while following (the record changed since) is no confirmation.
        XCTAssertEqual(evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(.manualZone)).exit, .unconfirmed)
    }

    // MARK: - The confirmed pair

    func testTheAgentsConfirmationNamesTheNodeOfThePair() {
        let first = evaluate(report(.confirmed(tokyo), client: global(5)), submission: submission(), verdict: .accept(tokyo))
        XCTAssertEqual(first.pair, ConfirmedPair(nodeEpoch: 5, zone: tokyo, at: t0))
        // Confirmed again with the same node and zone: the pair keeps the time it was first confirmed.
        let again = evaluate(report(.confirmed(tokyo), client: global(5)), submission: submission(), verdict: .accept(tokyo),
                             pair: first.pair, at: t0 + 600)
        XCTAssertEqual(again.pair, first.pair)
        // Another node: a new pair.
        let switched = evaluate(report(.confirmed(tokyo), client: global(6)), submission: submission(), verdict: .refuse(.unchanged),
                                pair: first.pair, at: t0 + 700)
        XCTAssertEqual(switched.pair, ConfirmedPair(nodeEpoch: 6, zone: tokyo, at: t0 + 700))
        // Without a client read there is no node to name: the pair stays as it was.
        let unread = evaluate(report(.confirmed(tokyo), client: ClientSummary(status: .locked, nodeEpoch: 9)), submission: submission(),
                              verdict: .refuse(.unchanged), pair: first.pair, at: t0 + 800)
        XCTAssertEqual(unread.pair, first.pair)
        XCTAssertEqual(evaluate(report(.confirmed(tokyo)), submission: submission(), verdict: .refuse(.unchanged), pair: nil).pair, nil)
        // The pair is the accepted zone's, under the helper's spelling.
        let manual = evaluate(report(.confirmed(tokyo), client: global(7)), submission: submission(), verdict: .refuse(.manualZone),
                              record: record(accepted: berlin, following: .manual))
        XCTAssertEqual(manual.pair, ConfirmedPair(nodeEpoch: 7, zone: berlin, at: t0))
    }

    func testAPairOfAnotherZoneThanTheAcceptedOneIsDropped() {
        let stale = ConfirmedPair(nodeEpoch: 3, zone: berlin, at: t0 - 60)
        XCTAssertNil(evaluate(report(.unconfirmed, client: global()), pair: stale).pair)
        XCTAssertNil(evaluate(nil, pair: stale).pair)
        XCTAssertFalse(thawed(report(.unconfirmed, client: global()), pair: stale))
    }

    // MARK: - The fast thaw

    func testRightAfterAWakeTheSameNodeCountsAsConfirmedAtOnce() {
        let outcome = evaluate(report(.unconfirmed, client: global()), submission: submission(), verdict: .accept(tokyo), pair: oldPair,
                               change: t0 - 10)
        XCTAssertEqual(outcome.exit, .confirmed(tokyo))
        XCTAssertEqual(outcome.basis, .fastThaw)
        // The pair is not renewed by the fast thaw (its node, its zone and when it was first
        // confirmed stay); it remembers the change it was carried across, so that later changes do
        // not carry it further (LockExitAdversarialTests).
        XCTAssertEqual(outcome.pair, ConfirmedPair(nodeEpoch: oldPair.nodeEpoch, zone: oldPair.zone, at: oldPair.at, thawedAcross: t0 - 10),
                       "the pair is not renewed by the fast thaw")
        // Without any submission on record (the helper restarted): the pair is the helper's own.
        XCTAssertTrue(thawed(report(.unconfirmed, client: global())))
    }

    func testNeverWithoutAClientThatWasReadAndSaysEverythingGoesThroughOneNode() {
        let clients: [ClientSummary?] = [
            nil, ClientSummary(status: .noInterface, nodeEpoch: 3), ClientSummary(status: .locked, nodeEpoch: 3),
            ClientSummary(status: .conflicting, nodeEpoch: 3), global(tun: nil), global(tun: false), global(mode: .rule),
            global(mode: .direct), global(mode: .unknown), global(endsDirect: true),
        ]
        for client in clients {
            XCTAssertFalse(thawed(report(.unconfirmed, client: client)), "\(String(describing: client))")
            XCTAssertEqual(evaluate(report(.unconfirmed, client: client), pair: oldPair, change: t0 - 10).exit, .unconfirmed)
        }
        XCTAssertTrue(thawed(report(.unconfirmed, client: global())))
    }

    func testNeverAcrossAChangeOfNode() {
        XCTAssertFalse(thawed(report(.unconfirmed, client: global(4))))
        XCTAssertFalse(thawed(report(.unconfirmed, client: global(2))))
        // The agent confirms the new node: the normal way, and the pair names it from then on.
        let confirmed = evaluate(report(.confirmed(tokyo), client: global(4)), submission: submission(), verdict: .refuse(.unchanged),
                                 pair: oldPair, change: t0 - 10)
        XCTAssertEqual(confirmed.exit, .confirmed(tokyo))
        XCTAssertEqual(confirmed.pair?.nodeEpoch, 4)
    }

    func testOnlyRightAfterAWakeOrAChangeOfTheNetwork() {
        let unconfirmed = report(.unconfirmed, client: global())
        XCTAssertFalse(evaluate(unconfirmed, pair: oldPair, change: nil).basis == .fastThaw, "no change since the helper started")
        XCTAssertTrue(thawed(unconfirmed, change: t0 - LockExit.fastThawWindow))
        XCTAssertFalse(thawed(unconfirmed, change: t0 - LockExit.fastThawWindow - 0.001), "a background check that has not confirmed by now")
        // A clock stepped back a little after the wake still counts; further, not.
        XCTAssertTrue(thawed(unconfirmed, change: t0 + 5))
        XCTAssertFalse(thawed(unconfirmed, change: t0 + LockExit.fastThawWindow + 1))
        XCTAssertFalse(thawed(unconfirmed, change: .nan))
        XCTAssertFalse(thawed(unconfirmed, at: .infinity))
        // A pair first confirmed after the change is the agent's fresh word: its going unconfirmed
        // again is a disagreement, and freezes.
        XCTAssertFalse(thawed(unconfirmed, pair: ConfirmedPair(nodeEpoch: 3, zone: tokyo, at: t0 - 5), change: t0 - 10))
        XCTAssertTrue(thawed(unconfirmed, pair: ConfirmedPair(nodeEpoch: 3, zone: tokyo, at: t0 - 10), change: t0 - 10))
    }

    func testNeverWhileFollowingIsStoppedOrAfterARefusal() {
        let unconfirmed = report(.unconfirmed, client: global())
        XCTAssertFalse(thawed(unconfirmed, record: record(following: .stopped)))
        for reason in RefusalReason.allCases where reason != .unchanged {
            XCTAssertFalse(thawed(unconfirmed, submission: submission(), verdict: .refuse(reason)), reason.rawValue)
        }
        XCTAssertTrue(thawed(unconfirmed, submission: submission(), verdict: .refuse(.unchanged)))
        XCTAssertTrue(thawed(unconfirmed, submission: submission(), verdict: .accept(tokyo)))
        // An administrator's zone: its own refusal is none.
        let manual = record(accepted: tokyo, following: .manual)
        XCTAssertTrue(thawed(unconfirmed, submission: submission(berlin), verdict: .refuse(.manualZone), record: manual))
    }

    func testAConfirmationTheHelperHasNoVerdictForIsTakenLikeTheUnconfirmedOne() {
        // The helper restarted during the sleep: the agent's confirmation of the pair's zone is no
        // worse than its unconfirmed state would be.
        XCTAssertTrue(thawed(report(.confirmed(tokyo), client: global())))
        XCTAssertTrue(thawed(report(.confirmed("Asia/Tokyo"), client: global()), submission: submission(berlin), verdict: .refuse(.unchanged)))
        // Another zone than the pair's: nothing to go by.
        XCTAssertFalse(thawed(report(.confirmed(berlin), client: global())))
        // The helper took another zone since: the pair is the old zone's, and is dropped.
        XCTAssertFalse(thawed(report(.confirmed(tokyo), client: global()), record: record(accepted: berlin)))
    }

    // MARK: - Scenarios

    /// A lid opened after a night: the same node, the apps thaw as soon as the local facts are
    /// clear, the agent's background check confirms the exit, and a later disagreement freezes.
    func testAWakeWithTheSameNodeThawsAtOnceAndADisagreementLaterFreezes() {
        let helper = record()
        let sub = submission()
        let night = t0 - 8 * 3_600
        // Before the sleep: confirmed, with node 3.
        var outcome = evaluate(report(.confirmed(tokyo), client: global()), submission: sub, verdict: .accept(tokyo), record: helper, at: night)
        XCTAssertEqual(outcome.exit, .confirmed(tokyo))
        let pair = outcome.pair
        let wake = t0
        // A report sent just before the sleep, composed by the helper just after the wake: the
        // pair keeps its time.
        outcome = evaluate(report(.confirmed(tokyo), client: global()), submission: sub, verdict: .accept(tokyo), record: helper,
                           pair: pair, change: wake, at: wake + 0.2)
        XCTAssertEqual(outcome.pair, pair)
        // The agent's first report after the wake: unconfirmed, settling. Thawed at once.
        outcome = evaluate(report(.unconfirmed, client: global()), submission: sub, verdict: .accept(tokyo), record: helper,
                           pair: outcome.pair, change: wake, at: wake + 1)
        XCTAssertEqual(outcome.basis, .fastThaw)
        // Its check confirms the same exit: the normal way.
        outcome = evaluate(report(.confirmed(tokyo), client: global()), submission: sub, verdict: .accept(tokyo), record: helper,
                           pair: outcome.pair, change: wake, at: wake + 11)
        XCTAssertEqual(outcome.basis, .verdict)
        // A check that cannot confirm anything, once the window is over: frozen.
        outcome = evaluate(report(.unconfirmed, client: global()), submission: sub, verdict: .accept(tokyo), record: helper,
                           pair: outcome.pair, change: wake, at: wake + LockExit.fastThawWindow + 1)
        XCTAssertEqual(outcome.exit, .unconfirmed)
    }

    func testAfterARestartOfTheHelperTheExitWaitsForTheAgent() {
        // The helper starts: no change seen, no submission in memory, the pair in its record.
        let outcome = evaluate(report(.confirmed(tokyo), client: global()), pair: oldPair, change: nil)
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertEqual(outcome.basis, .noVerdict)
        XCTAssertEqual(outcome.pair, oldPair, "kept for the next wake")
    }

    // MARK: - Printing

    func testNothingPrintedNamesTheZone() {
        let outcome = evaluate(report(.confirmed(tokyo), client: global()), submission: submission(), verdict: .accept(tokyo))
        for value in [outcome as Any, outcome.pair as Any, ConfirmedPair(nodeEpoch: 1, zone: tokyo, at: t0)] {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                XCTAssertFalse(text.contains("Tokyo"), text)
            }
        }
        XCTAssertEqual(String(describing: outcome), "exit confirmed (verdict), a confirmed pair")
    }

    // MARK: - What must never happen

    /// Random reports, submissions, verdicts, records, pairs, changes and times: never confirmed
    /// while the record says stopped, or after a refusal of the current submission other than
    /// "unchanged" (and "manual zone" while an administrator's zone stands, which is the spec's
    /// "a manual zone counts as confirmed"); never confirmed without a report that says unconfirmed
    /// or confirmed; the fast thaw only with a global client read on the pair's node right after a
    /// change; and the pair dropped whenever the exit turns out direct or stopped.
    func testOverRandomInputsTheExitIsNeverConfirmedAgainstTheHelpersWord() {
        // Weighted towards what the helper meets most (Tokyo accepted, followed, the node of the
        // pair, a change a moment ago), so that confirmations and fast thaws are many among the rest.
        let zones: [ZoneID?] = [nil, tokyo, tokyo, tokyo, berlin, "Asia/Calcutta", "Asia/Kolkata", "", "Atlantis"]
        let exits: [ExitState] = [.unconfirmed, .unconfirmed, .confirmed(tokyo), .confirmed(tokyo), .confirmed(berlin),
                                  .confirmed("Asia/Kolkata"), .confirmed(""), .direct, .unstable, .stoppedFollowing]
        let clients: [ClientSummary?] = [nil, global(3), global(3), global(3), global(4), global(3, tun: false), global(3, mode: .rule),
                                         global(3, endsDirect: true), ClientSummary(status: .locked, nodeEpoch: 3)]
        var verdicts: [HelperVerdict?] = [nil, .accept(tokyo), .accept(tokyo), .refuse(.unchanged), .refuse(.unchanged), .accept(berlin),
                                          .accept("Asia/Kolkata")]
        verdicts += RefusalReason.allCases.map { HelperVerdict.refuse($0) }
        let followings: [HelperRecord.Following] = [.following, .following, .following, .manual, .stopped]
        var random = ChaosRandom(seed: 2_026_120_101)
        var confirmedCount = 0, fastThaws = 0
        for _ in 0..<60_000 {
            var helper = record(accepted: random.pick(zones), following: random.pick(followings))
            if random.chance(0.1) { helper.enabled = false }
            let agent = random.chance(0.05) ? nil : AgentReport(version: "0.3.0", exit: random.pick(exits), client: random.pick(clients))
            let sub = random.chance(0.2) ? nil : submission(random.pick([tokyo, tokyo, berlin, "Asia/Calcutta"]),
                                                            evidence: random.pick(ExitProposalSubmission.Evidence.allCases))
            let verdict = random.pick(verdicts)
            let now = t0 + random.uniform(-40, 40)
            let pair = random.chance(0.2) ? nil : ConfirmedPair(nodeEpoch: random.pick([3, 3, 4]),
                                                                zone: random.pick([tokyo, tokyo, berlin, "Asia/Kolkata"]),
                                                                at: t0 + random.uniform(-200, 30))
            let change: Timestamp? = random.chance(0.2) ? nil : t0 + random.uniform(-60, 20)
            let outcome = LockExit.evaluate(agent: agent, lastSubmission: sub, lastVerdict: verdict, record: helper, confirmedPair: pair,
                                            lastChange: change, now: now)
            XCTAssertEqual(LockExit.compose(agent: agent, lastSubmission: sub, lastVerdict: verdict, record: helper, confirmedPair: pair,
                                            lastChange: change, now: now), outcome.exit)
            let context = "\(String(describing: agent)) \(String(describing: verdict)) \(helper.following) -> \(outcome)"
            switch agent?.exit {
            case .direct?, .unstable?, .stoppedFollowing?:
                XCTAssertEqual(outcome.exit, agent?.exit, context)
            default: break
            }
            if case .direct = outcome.exit { XCTAssertNil(outcome.pair, context) }
            if case .stoppedFollowing = outcome.exit { XCTAssertNil(outcome.pair, context) }
            guard case .confirmed = outcome.exit else { continue }
            confirmedCount += 1
            XCTAssertNotEqual(helper.following, .stopped, context)
            XCTAssertNotNil(agent, context)
            if case .refuse(let reason)? = verdict {
                XCTAssertTrue(reason == .unchanged || (reason == .manualZone && helper.following == .manual), context)
            }
            if outcome.basis == .fastThaw {
                fastThaws += 1
                let client = agent?.client
                XCTAssertEqual(client?.status, .read, context)
                XCTAssertEqual(client?.mode, .global, context)
                XCTAssertEqual(client?.tunEnabled, true, context)
                XCTAssertEqual(client?.globalEndsDirect, false, context)
                XCTAssertEqual(client?.nodeEpoch, pair?.nodeEpoch, context)
                XCTAssertLessThanOrEqual(abs(now - change!), LockExit.fastThawWindow, context)
                XCTAssertLessThanOrEqual(pair!.at, change!, context)
                XCTAssertTrue(ZoneCatalog.equivalent(pair!.zone, helper.acceptedZone ?? ""), context)
            } else if outcome.basis == .verdict, case .confirmed(let zone)? = agent?.exit {
                XCTAssertTrue(ZoneCatalog.equivalent(zone, helper.acceptedZone ?? ""), context)
            }
        }
        XCTAssertGreaterThan(confirmedCount, 1_000)
        XCTAssertGreaterThan(fastThaws, 50)
    }
}
