import XCTest
@testable import ZCCore

/// Which process a signal of the helper's freeze executor may reach (WP2 review): judged on what the
/// kernel says about the pid when the signal goes out, not on the table the plan was made from.
final class FreezeSignalTests: XCTestCase {
    private let owner: UInt32 = 501
    private let started: Timestamp = 1_800_000_000.25

    func testTheRecordedProcessOfTheOwnerIsReached() {
        XCTAssertTrue(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started, uid: owner, owner: owner))
    }

    func testLaunchdAndThePidsKillReadsAsGroupsAreNeverReached() {
        for pid: Int32 in [1, 0, -1, -4242] {
            XCTAssertFalse(FreezeSignal.mayReach(pid: pid, recordedStart: started, start: started, uid: owner, owner: owner), "pid \(pid)")
        }
    }

    func testAPidTakenOverByAnotherProcessIsLeftAlone() {
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started + 0.000001, uid: owner, owner: owner))
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: nil, uid: owner, owner: owner))
    }

    func testAProcessThatRunsAsRootOrAnotherUserNowIsNotReached() {
        // It ran a set-user-ID program between the reading of the table and the signal.
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started, uid: 0, owner: owner))
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started, uid: 502, owner: owner))
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started, uid: nil, owner: owner))
    }

    func testNothingIsReachedForRootAsOwnerOrWithoutARecordedStartThatIsANumber() {
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: started, start: started, uid: 0, owner: 0))
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: .nan, start: .nan, uid: owner, owner: owner))
        XCTAssertFalse(FreezeSignal.mayReach(pid: 4242, recordedStart: .infinity, start: .infinity, uid: owner, owner: owner))
    }
}
