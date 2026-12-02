import XCTest
@testable import ZCCore

/// The zone guard (spec v2 §2.7): put the accepted zone back when something else changed the link,
/// at most twice in ten minutes, then an alarm that stands for ten minutes, or until the accepted
/// zone changes, an administrator acts or the cause is gone.
final class ZoneGuardTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let t0: Timestamp = 1_800_000_000

    private func decide(link: ZoneID?, accepted: ZoneID? = "Asia/Tokyo", transition: Bool = false, history: [Timestamp] = [],
                        at now: Timestamp? = nil) -> ZoneGuardDecision {
        ZoneGuard.decide(linkZone: link, acceptedZone: accepted, inTransition: transition, history: history, now: now ?? t0)
    }

    func testALinkThatHoldsTheAcceptedZoneIsLeftAlone() {
        XCTAssertEqual(decide(link: tokyo), .ok)
        // Under another of its names: no write, which would only give the link a new change time.
        XCTAssertEqual(decide(link: "Asia/Calcutta", accepted: "Asia/Kolkata"), .ok)
        XCTAssertEqual(decide(link: "Asia/Kolkata", accepted: "Asia/Calcutta", history: [t0 - 10, t0 - 5]), .ok, "even at the alarm")
    }

    func testAnotherZoneIsPutBack() {
        XCTAssertEqual(decide(link: "Europe/Berlin"), .rewrite)
        // A link that cannot be read is no link to the accepted zone.
        XCTAssertEqual(decide(link: nil), .rewrite)
        XCTAssertEqual(decide(link: ""), .rewrite)
        XCTAssertEqual(decide(link: "Asia/Tokyo/../Shanghai"), .rewrite)
    }

    func testDuringTheHelpersOwnChangeOrWithoutAnAcceptedZoneThereIsNothingToGuard() {
        XCTAssertEqual(decide(link: "Europe/Berlin", transition: true), .ok)
        XCTAssertEqual(decide(link: nil, transition: true, history: [t0 - 10, t0 - 5]), .ok)
        XCTAssertEqual(decide(link: "Europe/Berlin", accepted: nil), .ok)
    }

    func testAnAcceptedZoneThatIsNoZoneIsNeverWritten() {
        XCTAssertEqual(decide(link: "Europe/Berlin", accepted: ""), .alarm)
        XCTAssertEqual(decide(link: "Europe/Berlin", accepted: "Asia/Tokyo/../Shanghai"), .alarm)
    }

    func testTwiceInTenMinutesThenTheAlarm() {
        var history: [Timestamp] = []
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history), .rewrite)
        history = ZoneGuard.recordRewrite(at: t0, history: history)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 60), .rewrite)
        history = ZoneGuard.recordRewrite(at: t0 + 60, history: history)
        XCTAssertEqual(history, [t0, t0 + 60])
        // A third time within the ten minutes: a fight the helper does not win.
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 120), .alarm)
        // It stands while the last rewrite is less than ten minutes old...
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 60 + ZoneGuard.window - 1), .alarm)
        // ...then the zone is put back once more: the cause may be gone (review HR-5).
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 60 + ZoneGuard.window), .rewrite)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 86_400), .rewrite)
        // A change right after that one: the alarm again, at once.
        history = ZoneGuard.recordRewrite(at: t0 + 60 + ZoneGuard.window, history: history)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 60 + ZoneGuard.window + 30), .alarm)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: [], at: t0 + 86_400), .rewrite)
    }

    func testRewritesMoreThanTenMinutesApartAreEachAllowed() {
        var history: [Timestamp] = []
        for hour in 0..<10 {
            let now = t0 + Double(hour) * 3_600
            XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: now), .rewrite, "hour \(hour)")
            history = ZoneGuard.recordRewrite(at: now, history: history)
        }
        XCTAssertEqual(decide(link: "Europe/Berlin", history: [t0, t0 + ZoneGuard.window], at: t0 + 2 * ZoneGuard.window), .rewrite,
                       "exactly ten minutes apart is not within ten minutes")
        XCTAssertEqual(decide(link: "Europe/Berlin", history: [t0, t0 + ZoneGuard.window - 0.001], at: t0 + ZoneGuard.window + 1), .alarm)
    }

    func testAClockSetBackGivesNoExtraRewrite() {
        // The rewrites are compared with each other, in time order, however the clock reads now.
        XCTAssertEqual(decide(link: "Europe/Berlin", history: [t0 + 60, t0], at: t0 - 86_400), .alarm)
        XCTAssertEqual(ZoneGuard.recordRewrite(at: t0 - 10, history: [t0 + 60, t0]), [t0 - 10, t0, t0 + 60])
    }

    func testTheHistoryIsBoundedAndHoldsOnlyTimes() {
        var history: [Timestamp] = []
        for n in 0..<40 { history = ZoneGuard.recordRewrite(at: t0 + Double(n) * 3_600, history: history) }
        XCTAssertEqual(history.count, ZoneGuard.maxHistory)
        XCTAssertEqual(history.last, t0 + 39 * 3_600)
        XCTAssertEqual(ZoneGuard.recordRewrite(at: .nan, history: [t0, .infinity]), [t0])
        XCTAssertEqual(decide(link: "Europe/Berlin", history: [.nan, .nan, .infinity, -.infinity]), .rewrite)
    }

    // MARK: - Who clears the history

    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Europe/Berlin", "America/New_York"])

    private func guarded() -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = tokyo
        record.zoneGuardRewrites = [t0, t0 + 60]
        return record
    }

    func testANewAcceptedZoneOrAnAdministratorClearsTheAlarm() {
        XCTAssertEqual(decide(link: "Europe/Berlin", history: guarded().zoneGuardRewrites), .alarm)
        // The exit moves to another region and the helper takes it.
        var record = guarded()
        let exit = ExitProposalSubmission(ip: IPAddress("203.0.113.7")!, zone: "Europe/Berlin", evidence: .throughNode)
        XCTAssertEqual(HelperPolicy.consider(exit, record: &record, now: t0 + 120, catalog: catalog), .accept("Europe/Berlin"))
        XCTAssertEqual(record.zoneGuardRewrites, [])
        // The same zone again changes nothing, the count included.
        var same = guarded()
        let again = ExitProposalSubmission(ip: IPAddress("203.0.113.7")!, zone: tokyo, evidence: .throughNode)
        XCTAssertEqual(HelperPolicy.consider(again, record: &same, now: t0 + 120, catalog: catalog), .refuse(.unchanged))
        XCTAssertEqual(same.zoneGuardRewrites, [t0, t0 + 60])
        // An administrator: a zone of their own, following again, or restoring everything.
        for act in [{ (r: inout HelperRecord) in _ = HelperPolicy.manual("America/New_York", record: &r, now: self.t0, catalog: self.catalog) },
                    { (r: inout HelperRecord) in _ = HelperPolicy.manual(nil, record: &r, now: self.t0, catalog: self.catalog) },
                    { (r: inout HelperRecord) in HelperPolicy.restoreAll(record: &r, now: self.t0) }] {
            var record = guarded()
            act(&record)
            XCTAssertEqual(record.zoneGuardRewrites, [])
        }
    }

    // MARK: - When the cause goes

    /// Field review HELPER-SIP-3, LOCK-5: the owner turned Location Services off, and the guard
    /// still waited out its ten minutes with the apps frozen.
    func testLocationServicesGoingOffIsTheCauseGone() {
        XCTAssertTrue(ZoneGuard.causeGone(before: true, after: false))
        XCTAssertTrue(ZoneGuard.causeGone(before: nil, after: false), "the first reading after a start")
        XCTAssertFalse(ZoneGuard.causeGone(before: false, after: false), "off and off again is no news")
        XCTAssertFalse(ZoneGuard.causeGone(before: true, after: true))
        XCTAssertFalse(ZoneGuard.causeGone(before: false, after: true))
        XCTAssertFalse(ZoneGuard.causeGone(before: true, after: nil), "a lost reading is not off")
        XCTAssertFalse(ZoneGuard.causeGone(before: nil, after: nil))
    }

    func testOnceTheCauseIsGoneTheZoneIsPutBackAtOnce() {
        // The fight: two rewrites a minute apart, the alarm at the third change.
        var history = ZoneGuard.recordRewrite(at: t0 + 60, history: ZoneGuard.recordRewrite(at: t0, history: []))
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 120), .alarm)
        // The agent's next report shows Location Services off: the helper clears the history.
        if ZoneGuard.causeGone(before: true, after: false) { history = [] }
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 125), .rewrite, "not ten minutes later")
        // Should something still change the zone, the limit holds as before.
        history = ZoneGuard.recordRewrite(at: t0 + 125, history: history)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 130), .rewrite)
        history = ZoneGuard.recordRewrite(at: t0 + 130, history: history)
        XCTAssertEqual(decide(link: "Europe/Berlin", history: history, at: t0 + 135), .alarm)
    }

    /// A writer that keeps changing the zone at random moments, against the guard and the helper:
    /// never more than two rewrites within ten minutes; once the alarm stands it stays until the
    /// history is cleared; and the link is never written while it holds the accepted zone.
    func testAgainstAnyRunOfForeignChangesTheGuardNeverFightsMoreThanItMay() {
        var random = ChaosRandom(seed: 7_202_612)
        var rewrites = 0, alarms = 0
        for run in 0..<200 {
            var now = t0
            var link: ZoneID? = tokyo
            var history: [Timestamp] = []
            var performed: [Timestamp] = []
            var alarmed = false
            for _ in 0..<80 {
                now += Double(random.below(900))
                switch random.below(5) {
                case 0: link = random.pick(["Europe/Berlin", "America/New_York", nil, "Asia/Calcutta"])
                case 1:
                    // An administrator acts.
                    history = []
                    performed = []
                    alarmed = false
                default: break
                }
                let decision = decide(link: link, history: history, at: now)
                if let current = link, ZoneCatalog.isPassable(current), ZoneCatalog.equivalent(current, tokyo) {
                    XCTAssertEqual(decision, .ok, "run \(run)")
                }
                // The alarm stands while the last rewrite is less than ten minutes old.
                if alarmed, decision != .ok, let last = performed.last, now - last < ZoneGuard.window {
                    XCTAssertEqual(decision, .alarm, "run \(run): the alarm stands")
                }
                switch decision {
                case .rewrite:
                    rewrites += 1
                    link = tokyo
                    history = ZoneGuard.recordRewrite(at: now, history: history)
                    performed.append(now)
                    let recent = performed.filter { now - $0 < ZoneGuard.window }
                    XCTAssertLessThanOrEqual(recent.count, ZoneGuard.rewritesPerWindow, "run \(run)")
                case .alarm:
                    alarms += 1
                    alarmed = true
                case .ok:
                    break
                }
            }
        }
        XCTAssertGreaterThan(rewrites, 1_000)
        XCTAssertGreaterThan(alarms, 100)
    }
}
