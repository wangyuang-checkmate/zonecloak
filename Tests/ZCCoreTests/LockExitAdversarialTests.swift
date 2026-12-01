import XCTest
@testable import ZCCore

/// The exit composition (spec v2 §2.1, §2.3, §2.4), read adversarially: the helper's glue as the
/// spec describes it (it composes at every event with the agent's latest report, keeps the pair
/// the outcome hands back, and passes the time of the latest wake or network change), driven
/// through sequences rather than single rows.
final class LockExitAdversarialTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let shanghai = "Asia/Shanghai"
    private let t0: Timestamp = 1_800_000_000
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Europe/Berlin"])

    private func global(_ epoch: Int = 3) -> ClientSummary {
        ClientSummary(status: .read, mode: .global, tunEnabled: true, globalEndsDirect: false, nodeEpoch: epoch)
    }

    private func report(_ exit: ExitState, client: ClientSummary? = nil) -> AgentReport {
        AgentReport(version: "0.3.0", exit: exit, client: client)
    }

    private func record(accepted: ZoneID? = "Asia/Tokyo", following: HelperRecord.Following = .following) -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = accepted
        record.following = following
        return record
    }

    private func submission(_ zone: String = "Asia/Tokyo", ip: String = "203.0.113.7",
                            evidence: ExitProposalSubmission.Evidence = .throughNode) -> ExitProposalSubmission {
        ExitProposalSubmission(ip: IPAddress(ip)!, zone: zone, evidence: evidence)
    }

    /// The helper as spec v2 §3 describes its lock loop, as far as the exit goes: the agent's
    /// latest report, the last submission and its verdict, the pair it keeps from one composition
    /// to the next, and the latest wake or network change it saw.
    private struct Helper {
        var record: HelperRecord
        var report: AgentReport?
        var submission: ExitProposalSubmission?
        var verdict: HelperVerdict?
        var pair: ConfirmedPair?
        var lastChange: Timestamp?

        mutating func compose(at now: Timestamp) -> LockExit.Outcome {
            let outcome = LockExit.evaluate(agent: report, lastSubmission: submission, lastVerdict: verdict, record: record,
                                            confirmedPair: pair, lastChange: lastChange, now: now)
            pair = outcome.pair
            return outcome
        }
    }

    /// A helper whose exit the agent confirmed an hour ago through node 3.
    private func confirmedHelper() -> Helper {
        var helper = Helper(record: record(), report: report(.confirmed(tokyo), client: global()), submission: submission(),
                            verdict: .accept(tokyo))
        XCTAssertEqual(helper.compose(at: t0 - 3_600).exit, .confirmed(tokyo))
        XCTAssertNotNil(helper.pair)
        return helper
    }

    // MARK: - The fast thaw's window

    /// A network that changes more often than a check takes (the agent abandons each check and
    /// settles again, so it never confirms anything): the fast thaw bridges the first change for
    /// its window and no longer. Every later change must not open a new window, or the apps would
    /// run on a pair confirmed hours ago with no check at all, for as long as the network flaps.
    func testAFlappingNetworkDoesNotKeepTheFastThawAliveBeyondItsWindow() {
        var helper = confirmedHelper()
        // Changes every ten seconds from t0 on; the agent's reports, every five seconds, say
        // unconfirmed through the same node (it never gets past the settle delay).
        var thawedUntil: Timestamp?
        var time = t0
        while time <= t0 + 300 {
            if (time - t0).truncatingRemainder(dividingBy: 10) == 0 {
                helper.lastChange = time
                if time == t0 { helper.report = report(.confirmed(tokyo), client: global()) }   // the stale report
                _ = helper.compose(at: time)
            }
            helper.report = report(.unconfirmed, client: global())
            let outcome = helper.compose(at: time)
            if outcome.basis == .fastThaw { thawedUntil = time }
            time += 5
        }
        XCTAssertNotNil(thawedUntil, "the first change is bridged")
        XCTAssertLessThanOrEqual(thawedUntil ?? .infinity, t0 + LockExit.fastThawWindow,
                                 "thawed on the old pair \(String(describing: thawedUntil.map { $0 - t0 })) s after the first change")
    }

    /// Once the agent has confirmed the exit again, the next change gets its window again.
    func testAfterTheAgentConfirmsAgainTheNextChangeIsBridgedAgain() {
        var helper = confirmedHelper()
        helper.lastChange = t0
        helper.report = report(.unconfirmed, client: global())
        XCTAssertEqual(helper.compose(at: t0 + 1).basis, .fastThaw)
        XCTAssertEqual(helper.compose(at: t0 + 31).exit, .unconfirmed, "the window of the first change is over")
        // A second change while nothing was confirmed since: no new window.
        helper.lastChange = t0 + 40
        XCTAssertEqual(helper.compose(at: t0 + 41).exit, .unconfirmed)
        // The agent's check confirms the exit through the same node: thawed the normal way.
        helper.report = report(.confirmed(tokyo), client: global())
        XCTAssertEqual(helper.compose(at: t0 + 55).basis, .verdict)
        // A change after that confirmation is bridged as the first one was.
        helper.lastChange = t0 + 100
        helper.report = report(.unconfirmed, client: global())
        XCTAssertEqual(helper.compose(at: t0 + 101).basis, .fastThaw)
        XCTAssertEqual(helper.compose(at: t0 + 130).basis, .fastThaw)
        XCTAssertEqual(helper.compose(at: t0 + 131).exit, .unconfirmed)
    }

    /// The window of a change that is not bridged yet still runs from that change (a wake after a
    /// night: the pair is hours old, the change a second ago).
    func testAWakeAfterANightIsBridgedAtOnce() {
        var helper = confirmedHelper()
        helper.lastChange = t0 + 8 * 3_600
        helper.report = report(.unconfirmed, client: global())
        XCTAssertEqual(helper.compose(at: t0 + 8 * 3_600 + 1).exit, .confirmed(tokyo))
    }

    /// The pair the record keeps across a restart of the helper carries what the fast thaw already
    /// bridged: a restarted helper does not grant a lapsed bridge a second window.
    func testWhatTheFastThawBridgedSurvivesTheRecord() throws {
        var helper = confirmedHelper()
        helper.lastChange = t0
        helper.report = report(.unconfirmed, client: global())
        XCTAssertEqual(helper.compose(at: t0 + 1).basis, .fastThaw)
        var record = helper.record
        record.confirmedPair = helper.pair
        let restarted = try HelperRecord.decode(try record.encoded())
        XCTAssertEqual(restarted.confirmedPair, helper.pair)
        // The helper restarted; it sees the network change again a minute later.
        var again = Helper(record: restarted, report: report(.unconfirmed, client: global()), pair: restarted.confirmedPair,
                           lastChange: t0 + 60)
        XCTAssertEqual(again.compose(at: t0 + 61).exit, .unconfirmed)
    }

    // MARK: - A node change

    /// Spec v2 §2.3: a change of node makes the exit unconfirmed until the agent confirms again,
    /// within the fast thaw's window and after an accepted verdict alike.
    func testANewNodeIsNeverThawedOnTheOldNodesPair() {
        var helper = confirmedHelper()
        helper.lastChange = t0
        helper.report = report(.unconfirmed, client: global(4))
        let outcome = helper.compose(at: t0 + 1)
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertNotEqual(outcome.basis, .fastThaw)
        // Back to node 3 (a group flapping between two nodes): the old pair is still node 3's.
        helper.report = report(.unconfirmed, client: global(3))
        XCTAssertEqual(helper.compose(at: t0 + 2).basis, .fastThaw)
    }

    // MARK: - Stopped following and refusals

    /// Whatever the agent says and whatever else holds (a fresh pair, a change a moment ago, an
    /// accepted verdict): never confirmed while the helper's record says stopped.
    func testNothingIsConfirmedWhileTheRecordSaysStopped() {
        let stopped = record(following: .stopped)
        for exit in [ExitState.unconfirmed, .confirmed(tokyo), .direct, .unstable, .stoppedFollowing] {
            for verdict in [HelperVerdict?.none, .accept(tokyo), .refuse(.unchanged)] {
                let outcome = LockExit.evaluate(agent: report(exit, client: global()), lastSubmission: submission(), lastVerdict: verdict,
                                                record: stopped, confirmedPair: ConfirmedPair(nodeEpoch: 3, zone: tokyo, at: t0 - 60),
                                                lastChange: t0 - 1, now: t0)
                if case .confirmed = outcome.exit { XCTFail("\(exit) \(String(describing: verdict)) -> \(outcome)") }
            }
        }
    }

    // MARK: - The Mac's own zone (spec v2 §2.8 with §2.1)

    /// The accepted zone is the Mac's own (a node in the user's own city, taken while the client
    /// said the echo went through a node). Later the client cannot be read, nothing is known of
    /// the home network's IPv4, and an exit in that zone comes in: it may well be home. Spec v2
    /// §2.8: such an exit is taken only with the client's word or a fingerprint that knows the
    /// family; otherwise it is refused as homeZone, and the lock must not thaw on it.
    func testAnExitThatMayBeHomeIsNotConfirmedBecauseItsZoneIsAlreadyAccepted() {
        var helper = HelperRecord()
        helper.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        XCTAssertEqual(HelperPolicy.consider(submission(shanghai, evidence: .throughNode), record: &helper, now: 100, catalog: catalog),
                       .accept(shanghai))
        let home = submission(shanghai, ip: "198.51.100.23", evidence: .unverified)
        let verdict = HelperPolicy.consider(home, record: &helper, now: 200, catalog: catalog)
        XCTAssertEqual(verdict, .refuse(.homeZone))
        let exit = LockExit.compose(agent: report(.confirmed(shanghai)), lastSubmission: home, lastVerdict: verdict, record: helper,
                                    confirmedPair: nil, lastChange: nil, now: 200)
        XCTAssertEqual(exit, .unconfirmed)
    }

    /// The same when an administrator chose the Mac's own zone: a manual zone counts as confirmed,
    /// but not an exit that may be the home network.
    func testAnAdministratorsChoiceOfTheMacsOwnZoneDoesNotConfirmAnExitThatMayBeHome() {
        var helper = HelperRecord()
        helper.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        XCTAssertEqual(HelperPolicy.manual(shanghai, record: &helper, now: 50, catalog: catalog), .fixed(shanghai))
        let home = submission(shanghai, ip: "198.51.100.23", evidence: .unverified)
        let verdict = HelperPolicy.consider(home, record: &helper, now: 200, catalog: catalog)
        XCTAssertEqual(verdict, .refuse(.homeZone))
        XCTAssertEqual(LockExit.compose(agent: report(.confirmed(shanghai)), lastSubmission: home, lastVerdict: verdict, record: helper,
                                        confirmedPair: nil, lastChange: nil, now: 200), .unconfirmed)
        // With the client's word that the echo went through a node, it is the zone in effect.
        let node = submission(shanghai, evidence: .throughNode)
        XCTAssertEqual(HelperPolicy.consider(node, record: &helper, now: 300, catalog: catalog), .refuse(.unchanged))
    }

    /// The review's case 1 (refused-exit-thaws) end to end: the echo left at home while the client
    /// could not be read; the helper knows the home address. Direct, whatever zone it is in.
    func testAHomeEchoWithAnUnreadClientIsDirectEndToEnd() {
        var helper = HelperRecord()
        helper.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        var home = HomeFingerprint03(salt: "fixed-salt-for-tests-0001")!
        home.learn(IPAddress("198.51.100.23")!)
        helper.home = home
        XCTAssertEqual(HelperPolicy.consider(submission(), record: &helper, now: 100, catalog: catalog), .accept(tokyo))
        for zone in [tokyo, shanghai, "Europe/Berlin"] {
            let echo = submission(zone, ip: "198.51.100.23", evidence: .unverified)
            let verdict = HelperPolicy.consider(echo, record: &helper, now: 200, catalog: catalog)
            XCTAssertEqual(verdict, .refuse(.homeNetwork), zone)
            XCTAssertEqual(LockExit.compose(agent: report(.confirmed(zone)), lastSubmission: echo, lastVerdict: verdict, record: helper,
                                            confirmedPair: nil, lastChange: nil, now: 200), .direct, zone)
        }
    }

    // MARK: - Over random sequences

    /// Random runs of the helper's loop: reports (with node switches), changes of the network at
    /// any pace, the agent's confirmations, submissions and verdicts. The fast thaw never carries
    /// the exit further than its window from the first change since the agent last confirmed the
    /// pair through a client it read, and never across a node or zone other than the pair's.
    func testOverRandomRunsTheFastThawNeverOutlastsItsWindow() {
        var random = ChaosRandom(seed: 2_026_120_102)
        var thaws = 0
        for run in 0..<400 {
            var helper = confirmedHelper()
            var time = t0
            var epoch = 3
            var latestChange: Timestamp?
            // The change the fast thaw has been carrying the exit across since the agent last
            // confirmed it (the latest change at the first fast thaw after that confirmation).
            var bridged: Timestamp?
            for _ in 0..<120 {
                time += random.uniform(0.5, 12)
                switch random.below(10) {
                case 0, 1, 2:
                    // The helper composes on the change itself, with whatever the agent said last.
                    helper.lastChange = time
                    latestChange = time
                case 3:
                    if random.chance(0.3) { epoch += 1 }
                    helper.report = report(.unconfirmed, client: global(epoch))
                case 4:
                    helper.report = report(.confirmed(tokyo), client: global(epoch))
                default:
                    helper.report = report(.unconfirmed, client: global(epoch))
                }
                let outcome = helper.compose(at: time)
                // The agent's word through a client it read, as the helper takes it (a report sent
                // before a change and composed on it included): the next change is bridged afresh.
                if outcome.basis == .verdict { bridged = nil }
                guard outcome.basis == .fastThaw else { continue }
                thaws += 1
                XCTAssertEqual(outcome.exit, .confirmed(tokyo), "run \(run)")
                XCTAssertEqual(helper.report?.client?.nodeEpoch, outcome.pair?.nodeEpoch, "run \(run)")
                if bridged == nil { bridged = latestChange }
                let first = bridged ?? -.infinity
                XCTAssertLessThanOrEqual(abs(time - first), LockExit.fastThawWindow,
                                         "run \(run): thawed \(time - first) s after the change it first bridged")
            }
        }
        XCTAssertGreaterThan(thaws, 500)
    }
}
