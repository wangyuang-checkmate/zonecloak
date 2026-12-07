import XCTest
@testable import ZCCore

/// Location Services read on while their fix is chosen: tried again at once, then at most every
/// minute, a bounded number of times (0.4.0).
final class LocationRetryTests: XCTestCase {
    func testTheTimingTable() {
        // One retry state through a day of readings: (now, wanted, status, reading, busy) → tried.
        let rows: [(now: Timestamp, wanted: Bool, status: FixStatus?, reading: Bool?, busy: Bool, tried: Bool, line: UInt)] = [
            (0, true, .applied, false, false, false, #line),         // off: nothing to do
            (5, true, .applied, nil, false, false, #line),           // not known is not on
            (10, true, .applied, true, false, true, #line),          // on: at once
            (15, true, .pending, true, false, false, #line),         // the write is being checked
            (25, true, .cannotOnThisMac, true, false, false, #line), // within the minute
            (69.9, true, .cannotOnThisMac, true, false, false, #line),
            (70, true, .cannotOnThisMac, true, false, true, #line),  // a minute after the last try
            (75, true, .cannotOnThisMac, true, false, false, #line),
            (130, true, .cannotOnThisMac, true, true, false, #line), // a run is under way: not counted
            (131, true, .cannotOnThisMac, true, false, true, #line),
            (135, true, .applied, false, false, false, #line),       // read off: it took
            (136, true, .applied, true, false, true, #line),         // on again: at once, not after a minute
            (140, false, nil, true, false, false, #line),            // no longer chosen: not the helper's
            (141, true, nil, true, false, true, #line),              // chosen again: at once
            (150, true, .notWanted, true, false, false, #line),
        ]
        var retry = LocationRetry()
        for row in rows {
            XCTAssertEqual(retry.due(wanted: row.wanted, status: row.status, agentReading: row.reading, busy: row.busy, now: row.now),
                           row.tried, "at \(row.now)", line: row.line)
        }
    }

    func testItGivesUpAfterSomeTriesInARowUntilTheyReadOff() {
        var retry = LocationRetry()
        var tries: [Timestamp] = []
        // An hour of readings every five seconds, always on, the write never taking.
        for tick in 0..<720 {
            let now = Timestamp(tick * 5)
            if retry.due(wanted: true, status: .cannotOnThisMac, agentReading: true, busy: false, now: now) { tries.append(now) }
        }
        XCTAssertEqual(tries, [0, 60, 120, 180, 240], "at once, every minute, five times, then no more")
        XCTAssertTrue(retry.gaveUp)
        // Not known does not start it again; off does.
        XCTAssertFalse(retry.due(wanted: true, status: .cannotOnThisMac, agentReading: nil, busy: false, now: 4_000))
        XCTAssertFalse(retry.due(wanted: true, status: .cannotOnThisMac, agentReading: true, busy: false, now: 4_001))
        XCTAssertFalse(retry.due(wanted: true, status: .applied, agentReading: false, busy: false, now: 4_002))
        XCTAssertFalse(retry.gaveUp)
        XCTAssertTrue(retry.due(wanted: true, status: .applied, agentReading: true, busy: false, now: 4_003))
    }

    func testNeverMoreOftenThanOnceAMinuteWhateverTheReadingsDo() {
        var retry = LocationRetry()
        var tries: [Timestamp] = []
        // Unknown readings in between, a run under way now and then, the status flapping.
        for tick in 0..<400 {
            let now = Timestamp(tick)
            let reading: Bool? = tick % 3 == 0 ? nil : true
            let status: FixStatus? = tick % 7 == 0 ? .pending : .cannotOnThisMac
            if retry.due(wanted: true, status: status, agentReading: reading, busy: tick % 11 == 0, now: now) { tries.append(now) }
        }
        XCTAssertEqual(tries.count, LocationRetry.maxInARow)
        for (a, b) in zip(tries, tries.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, LocationRetry.interval) }
    }

    func testAClockThatJumpsDoesNotStopIt() {
        var retry = LocationRetry()
        XCTAssertTrue(retry.due(wanted: true, status: .applied, agentReading: true, busy: false, now: 1_000_000))
        // Back by a little: still within the minute. Back by a day: no reason to wait a day.
        XCTAssertFalse(retry.due(wanted: true, status: .cannotOnThisMac, agentReading: true, busy: false, now: 999_990))
        XCTAssertTrue(retry.due(wanted: true, status: .cannotOnThisMac, agentReading: true, busy: false, now: 900_000))
        XCTAssertFalse(retry.due(wanted: true, status: .cannotOnThisMac, agentReading: true, busy: false, now: .nan))
    }

    func testTheRunItAsksForIsLocationServicesAlone() {
        let wanted: [FixID] = [.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical]
        // Also where it was found impossible before: that is what is being tried again.
        for status in [FixStatus.applied, .pending, .cannotOnThisMac] {
            XCTAssertEqual(HelperFixes.tryable(scope: .location, wanted: wanted, status: [.locationServicesOff: status, .cityKeysRemoved: .cannotOnThisMac]),
                           [.locationServicesOff])
        }
        XCTAssertEqual(HelperFixes.tryable(scope: .location, wanted: [.cityKeysRemoved], status: [:]), [], "not chosen: not tried")
        XCTAssertFalse(HelperFixes.takesBackUnwanted(.location), "what is wanted does not change by a retry")
        // Off in locationd's file while the agent reads on: a write locationd never took up. The
        // retry restarts locationd alone, as the start and the administrator's word do.
        XCTAssertTrue(HelperFixes.restartsLocationdAlone(scope: .location, tried: [.locationServicesOff], steps: [], status: .applied,
                                                         originalOnRecord: true, agentReading: true, file: false))
        XCTAssertFalse(HelperFixes.restartsLocationdAlone(scope: .location, tried: [.locationServicesOff], steps: [], status: .applied,
                                                          originalOnRecord: true, agentReading: true, file: true))
        XCTAssertFalse(HelperFixes.restartsLocationdAlone(scope: .cities, tried: [.locationServicesOff], steps: [], status: .applied,
                                                          originalOnRecord: true, agentReading: true, file: false))
    }
}
