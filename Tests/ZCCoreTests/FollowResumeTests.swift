import XCTest
@testable import ZCCore

/// Following that resumes by itself (0.4.0): one hour after it stopped, twice as long for a stop
/// within 24 hours of a self-resume (at most eight hours), and never for anything but `.stopped`.
final class FollowResumeTests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Europe/Berlin", "America/New_York", "Asia/Shanghai"])
    private let hour: Double = 3600

    private func stopped(at since: Timestamp?, last: FollowResume? = nil) -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = "Asia/Tokyo"
        record.following = .stopped
        record.followingSince = since
        record.regionChanges = [since ?? 0]
        record.zoneGuardRewrites = [5, 6]
        record.followResume = last
        return record
    }

    func testTheWaitTable() {
        let day = 24 * hour
        let rows: [(stoppedAt: Timestamp, last: FollowResume?, wait: Double, line: UInt)] = [
            (10_000, nil, hour, #line),
            // Within 24 h of a self-resume: twice the wait before it, capped at eight hours.
            (10_000, FollowResume(at: 9_000, waited: hour), 2 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: 2 * hour), 4 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: 4 * hour), 8 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: 8 * hour), 8 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: 100 * hour), 8 * hour, #line),
            // The last second of the window, and the first after it.
            (100_000 + day - 1, FollowResume(at: 100_000, waited: 4 * hour), 8 * hour, #line),
            (100_000 + day, FollowResume(at: 100_000, waited: 4 * hour), hour, #line),
            // A clock stepped back between the resume and the stop wins nothing back.
            (9_000, FollowResume(at: 10_000, waited: hour), 2 * hour, #line),
            // What cannot be read as a wait is the first wait, never less.
            (10_000, FollowResume(at: 9_000, waited: 1), 2 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: -5), 2 * hour, #line),
            (10_000, FollowResume(at: 9_000, waited: .nan), hour, #line),
            (10_000, FollowResume(at: .infinity, waited: hour), hour, #line),
        ]
        for row in rows {
            XCTAssertEqual(HelperPolicy.resumeWait(stoppedAt: row.stoppedAt, last: row.last), row.wait, line: row.line)
        }
    }

    func testItResumesAfterAnHourAndNotASecondEarlier() {
        var record = stopped(at: 10_000)
        let before = record
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 10_000), .waiting(until: 13_600, restamped: false))
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 13_599), .waiting(until: 13_600, restamped: false))
        XCTAssertEqual(record, before, "waiting changes nothing")
        XCTAssertFalse(FollowResumeCheck.waiting(until: 1, restamped: false).changedRecord)

        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 13_600), .resumed)
        XCTAssertTrue(FollowResumeCheck.resumed.changedRecord)
        XCTAssertEqual(record.following, .following)
        XCTAssertEqual(record.followingSince, 13_600)
        XCTAssertEqual(record.regionChanges, [], "what stopped it is forgiven")
        XCTAssertEqual(record.followResume, FollowResume(at: 13_600, waited: hour))
        // Not an administrator's word: the zone guard's count stays, and so does the zone.
        XCTAssertEqual(record.zoneGuardRewrites, [5, 6])
        XCTAssertEqual(record.acceptedZone, "Asia/Tokyo")
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 20_000), .nothing)
    }

    func testOnlyAStopWithItsTimeOnRecordResumes() {
        for following in HelperRecord.Following.allCases where following != .stopped {
            var record = stopped(at: 10_000)
            record.following = following
            let before = record
            XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 1_000_000), .nothing, following.rawValue)
            XCTAssertEqual(record, before)
        }
        for since in [nil, Timestamp.nan, .infinity] as [Timestamp?] {
            var record = stopped(at: since)
            XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 1_000_000), .nothing)
            XCTAssertEqual(record.following, .stopped)
        }
        var record = stopped(at: 10_000)
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: .nan), .nothing)
        XCTAssertEqual(record.following, .stopped)
    }

    func testAStateThatCouldNotBeReadNeverResumesByItself() throws {
        var written = stopped(at: 10_000)
        written.following = .following
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: written.encoded()) as? [String: Any])
        object["following"] = "sideways"
        var record = try HelperRecord.decode(JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(record.following, .stopped)
        XCTAssertNil(record.followingSince, "such a stop has no time it began")
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 1_000_000), .nothing)
        XCTAssertEqual(record.following, .stopped)
    }

    func testAClockSteppedBackNeverResumesEarlyAndNeverWaitsForEver() {
        // A little back: waited for from the stop's own time.
        var record = stopped(at: 10_000)
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 9_000), .waiting(until: 13_600, restamped: false))
        XCTAssertEqual(record.followingSince, 10_000)
        // Further ahead than a whole wait: it cannot be placed, and the wait starts from now.
        record = stopped(at: 1_000_000)
        let check = HelperPolicy.resumeIfDue(record: &record, now: 9_000)
        XCTAssertEqual(check, .waiting(until: 12_600, restamped: true))
        XCTAssertTrue(check.changedRecord)
        XCTAssertEqual(record.following, .stopped)
        XCTAssertEqual(record.followingSince, 9_000)
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 12_599), .waiting(until: 12_600, restamped: false))
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: 12_600), .resumed)
    }

    /// The whole loop through `consider`: stop, resume, a change is taken, the next within the hour
    /// stops again and now waits two hours, then four, then eight, and eight again.
    func testEachStopSoonAfterASelfResumeWaitsTwiceAsLong() {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        let zones = ["Asia/Tokyo", "Europe/Berlin", "America/New_York"]
        func submit(at now: Timestamp) -> HelperVerdict {
            // Always another zone than the one in effect.
            let zone = zones.first { $0 != record.acceptedZone } ?? zones[0]
            let proposal = ExitProposalSubmission(ip: IPAddress("203.0.113.7")!, zone: zone, evidence: .throughNode)
            return HelperPolicy.consider(proposal, record: &record, now: now, catalog: catalog)
        }
        var now: Timestamp = 1_000
        guard case .accept = submit(at: now) else { return XCTFail("the first zone") }
        now += 10
        guard case .accept = submit(at: now) else { return XCTFail("one region change") }
        var waits: [Double] = []
        for _ in 0..<5 {
            now += 10
            XCTAssertEqual(submit(at: now), .refuse(.tooManyRegionChanges))
            XCTAssertEqual(record.following, .stopped)
            let stoppedAt = now
            guard case .waiting(let until, false) = HelperPolicy.resumeIfDue(record: &record, now: now) else { return XCTFail("waiting") }
            waits.append(until - stoppedAt)
            XCTAssertEqual(submit(at: until - 1), .refuse(.followingStopped))
            now = until
            XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: now), .resumed)
            now += 10
            guard case .accept = submit(at: now) else { return XCTFail("after a resume a change is taken") }
        }
        XCTAssertEqual(waits, [1, 2, 4, 8, 8].map { $0 * hour })
        // Quiet for a day: the next stop waits an hour again.
        now += 25 * hour
        guard case .accept = submit(at: now) else { return XCTFail("a change after a quiet day") }
        now += 10
        XCTAssertEqual(submit(at: now), .refuse(.tooManyRegionChanges))
        XCTAssertEqual(HelperPolicy.resumeIfDue(record: &record, now: now), .waiting(until: now + hour, restamped: false))
    }

    func testTheRecordKeepsTheLastResumeAndReadsAFileWithoutOne() throws {
        var record = stopped(at: 10_000, last: FollowResume(at: 9_000, waited: 7_200))
        let read = try HelperRecord.decode(record.encoded())
        XCTAssertEqual(read.followResume, FollowResume(at: 9_000, waited: 7_200))
        record.followResume = nil
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: record.encoded()) as? [String: Any])
        XCTAssertNil(object["followResume"])
        // Garbled: read as none, and the rest of the record is still read.
        object["followResume"] = ["at": "soon"]
        let garbled = try HelperRecord.decode(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(garbled.followResume)
        XCTAssertEqual(garbled.following, .stopped)
        XCTAssertEqual(garbled.followingSince, 10_000)
    }

    func testByHandItIsStillAnAdministratorsRequest() {
        XCTAssertEqual(HelperPolicy.classify(.manualZone(nil), record: stopped(at: 10_000), wantedFixes: []), .administrator)
        XCTAssertFalse(AdminRequest.manualZone(nil).canBeFree)
    }
}
