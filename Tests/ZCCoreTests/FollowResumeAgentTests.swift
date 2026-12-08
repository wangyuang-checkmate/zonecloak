import XCTest
@testable import ZCCore

/// Following that resumes by itself, end to end (0.4.0). The agent counts the exit's changes of
/// region as strictly as the helper does and counts them first: an exit that changes twice within
/// the hour stops the AGENT's following (`ExitFollow`), which then proposes nothing, so the helper
/// never hears of the second change and its own record goes on saying "following". A resume on
/// the helper's side alone would resume nothing there.
final class FollowResumeAgentTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"
    private let newYork = "America/New_York"
    private let losAngeles = "America/Los_Angeles"
    private let hour: Double = 3600

    private func move(_ sim: ExitFollowSim, to address: String, zone: String, country: String) {
        sim.exit = address
        for service in sim.zones.keys { sim.zones[service] = zone }
        sim.country = country
    }

    /// A machine that followed Tokyo, then London, and stopped when the exit went on to New York
    /// within the hour. The exit stays in New York. Returns it with the time it stopped.
    private func stoppedSim() -> (sim: ExitFollowSim, stoppedAt: Timestamp) {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        move(sim, to: "198.51.100.20", zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(london))
        move(sim, to: "192.0.2.30", zone: newYork, country: "US")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        let stoppedAt = sim.time(of: .stoppedFollowing) ?? sim.now
        sim.clear()
        return (sim, stoppedAt)
    }

    func testTheAgentsOwnStopResumesByItselfAfterAnHour() {
        let (sim, stoppedAt) = stoppedSim()
        // The helper took Tokyo and London and never saw New York: nothing for it to resume.
        var record = HelperRecord()
        record.acceptedZone = london
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: stoppedAt + 100 * hour), .nothing)

        sim.advance(stoppedAt + hour - 1 - sim.now)
        XCTAssertEqual(sim.state.status, .stoppedFollowing, "not a second early")
        XCTAssertTrue(sim.sent.isEmpty, "and nothing is asked meanwhile")
        sim.advance(31)
        XCTAssertFalse(sim.state.persisted.stoppedFollowing)
        XCTAssertEqual(sim.state.status, .confirmed(newYork), "the exit it stopped at is followed")
        XCTAssertEqual(sim.proposals.map(\.zone), [newYork], "and proposed to the helper")
        XCTAssertEqual(sim.sent.first?.at, stoppedAt + hour, "the machine asked to be woken for it")
        XCTAssertGreaterThan(sim.persistCount, 0)
    }

    func testAStopSoonAfterSuchAResumeWaitsTwiceAsLongAndNeverOverEightHours() {
        let (sim, firstStop) = stoppedSim()
        sim.advance(firstStop + hour + 30 - sim.now)
        XCTAssertEqual(sim.state.status, .confirmed(newYork))
        var waits: [Double] = []
        var zones = [(losAngeles, "203.0.113.40", "US"), (tokyo, "203.0.113.41", "JP"), (london, "203.0.113.42", "GB"),
                     (newYork, "203.0.113.43", "US"), (losAngeles, "203.0.113.44", "US")]
        while !zones.isEmpty {
            let (zone, address, country) = zones.removeFirst()
            // The change after a resume was taken; the next one within the hour stops it again.
            sim.clear()
            move(sim, to: address, zone: zone, country: country)
            sim.runCheck()
            sim.runCheck()
            XCTAssertEqual(sim.state.status, .stoppedFollowing, zone)
            let stoppedAt = sim.time(of: .stoppedFollowing) ?? sim.now
            sim.clear()
            // Until the machine follows again, a second at a time.
            var waited = 0.0
            while sim.state.persisted.stoppedFollowing, waited < 10 * hour {
                sim.advance(60)
                waited += 60
            }
            waits.append((sim.time(of: .unconfirmed) ?? 0) - stoppedAt)
            sim.advance(30)
            XCTAssertEqual(sim.state.status, .confirmed(zone))
        }
        XCTAssertEqual(waits, [2, 4, 8, 8, 8].map { $0 * hour })
    }

    func testTheWaitSurvivesARestartOfTheAgentAndAStopFromBeforeThisVersionStartsItsHourNow() throws {
        let (stopped, stoppedAt) = stoppedSim()
        let file = try JSONEncoder().encode(stopped.state.persisted)
        let restarted = ExitFollowSim(persisted: try JSONDecoder().decode(ExitFollowPersisted.self, from: file))
        restarted.now = stoppedAt + 600
        restarted.send(.tick)
        XCTAssertEqual(restarted.state.status, .stoppedFollowing, "a restart is no pardon")
        restarted.advance(hour - 600 - 1)
        XCTAssertEqual(restarted.state.status, .stoppedFollowing)
        XCTAssertTrue(restarted.sent.isEmpty)
        restarted.advance(31)
        XCTAssertEqual(restarted.state.status, .confirmed(tokyo), "the hour is counted from the stop, across the restart")

        // 0.3.1's file says only that following stopped, not when.
        let old = ExitFollowSim(persisted: try JSONDecoder().decode(ExitFollowPersisted.self, from: Data(#"{"stoppedFollowing":true}"#.utf8)))
        old.send(.tick)
        XCTAssertEqual(old.state.persisted.stoppedAt, old.now, "stamped at the first step")
        XCTAssertGreaterThan(old.persistCount, 0)
        old.advance(hour - 1)
        XCTAssertEqual(old.state.status, .stoppedFollowing)
        old.advance(31)
        XCTAssertEqual(old.state.status, .confirmed(tokyo))
        // A time that is no time is no time on record.
        for garbled in [#"{"stoppedFollowing":true,"stoppedAt":"soon"}"#, #"{"stoppedFollowing":true,"lastResume":7}"#] {
            let read = try JSONDecoder().decode(ExitFollowPersisted.self, from: Data(garbled.utf8))
            XCTAssertTrue(read.stoppedFollowing, garbled)
            XCTAssertNil(read.stoppedAt, garbled)
            XCTAssertNil(read.lastResume, garbled)
        }
    }

    func testAClockSetBackNeitherResumesEarlyNorWaitsForEver() {
        let (sim, stoppedAt) = stoppedSim()
        // Back by ten minutes: the stop lies "after now", and is waited for from its own time.
        sim.now = stoppedAt - 600
        sim.send(.tick)
        sim.advance(600 + hour - 1)
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        // Back by a year: the stop cannot be placed, and the hour starts again from now.
        sim.now = stoppedAt - 365 * 86_400
        sim.send(.tick)
        XCTAssertEqual(sim.state.persisted.stoppedAt, sim.now)
        sim.advance(hour - 1)
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        sim.advance(31)
        XCTAssertEqual(sim.state.status, .confirmed(newYork))
    }

    func testByHandItResumesAtOnceAndWhileTheVPNIsOffItResumesWithoutAsking() {
        let (sim, stoppedAt) = stoppedSim()
        sim.send(.manualCheck)
        XCTAssertFalse(sim.state.persisted.stoppedFollowing)
        XCTAssertNil(sim.state.persisted.stoppedAt, "no stop, no time of one")
        XCTAssertNil(sim.state.persisted.lastResume, "the user's own word is not a self-resume: the next stop waits an hour")

        let (off, offStoppedAt) = stoppedSim()
        off.pathClear = false
        off.send(.tick)
        off.advance(offStoppedAt + hour + 60 - off.now)
        XCTAssertFalse(off.state.persisted.stoppedFollowing)
        XCTAssertEqual(off.state.status, .unconfirmed)
        XCTAssertTrue(off.sent.isEmpty, "nothing is asked while the path is not clear")
        XCTAssertEqual(off.state.persisted.lastResume, FollowResume(at: offStoppedAt + hour, waited: hour))
        _ = stoppedAt
    }

    // MARK: - The helper's side

    /// The helper composes the exit from its verdict on the last submission (`LockExit`). The
    /// verdict that stopped following says "stopped" for as long as it is kept: after a resume
    /// the exit would still read "stopped following", and the agent sends an exit again only
    /// while the helper says "unconfirmed" (`ProtectionAgent.resubmitWanted`). So the resume
    /// forgets that verdict, as an administrator's "follow again" does.
    func testAfterTheHelpersOwnResumeTheExitIsUnconfirmedAndTheSameExitIsTakenWhenSentAgain() {
        let catalog = ZoneCatalog(names: [tokyo, london, newYork])
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        func submission(_ zone: ZoneID) -> ExitProposalSubmission {
            ExitProposalSubmission(ip: IPAddress("203.0.113.7")!, zone: zone, evidence: .throughNode)
        }
        guard case .accept = HelperPolicy.consider(submission(tokyo), record: &record, now: 1_000, catalog: catalog),
              case .accept = HelperPolicy.consider(submission(london), record: &record, now: 1_010, catalog: catalog) else {
            return XCTFail("the first zone and one change")
        }
        var lastSubmission: ExitProposalSubmission? = submission(newYork)
        var lastVerdict: HelperVerdict? = HelperPolicy.consider(submission(newYork), record: &record, now: 1_020, catalog: catalog)
        XCTAssertEqual(lastVerdict, .refuse(.tooManyRegionChanges))
        let report = AgentReport(version: "0.4.0", exit: .confirmed(newYork))
        func exit(at now: Timestamp) -> ExitState {
            LockExit.compose(agent: report, lastSubmission: lastSubmission, lastVerdict: lastVerdict, record: record, confirmedPair: nil,
                             lastChange: nil, now: now)
        }
        XCTAssertEqual(exit(at: 1_030), .stoppedFollowing)

        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, lastSubmission: &lastSubmission, lastVerdict: &lastVerdict, now: 2_000),
                       .waiting(until: 1_020 + hour, restamped: false))
        XCTAssertNotNil(lastVerdict, "waiting forgets nothing")
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, lastSubmission: &lastSubmission, lastVerdict: &lastVerdict, now: 1_020 + hour),
                       .resumed)
        XCTAssertNil(lastSubmission)
        XCTAssertNil(lastVerdict)
        XCTAssertEqual(exit(at: 1_030 + hour), .unconfirmed, "what the agent sends an exit again for")
        guard case .accept = HelperPolicy.consider(submission(newYork), record: &record, now: 1_040 + hour, catalog: catalog) else {
            return XCTFail("sent again after the resume, the exit is taken")
        }
    }
}
