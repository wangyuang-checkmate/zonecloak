import XCTest
@testable import ZCCore

/// What schema 2 of the helper's record adds (spec v2 §2.8): the owner, the Preboot original, the
/// zone guard's history, the frozen processes and the confirmed pair; and how a record of schema 1
/// reads.
final class HelperRecordV2Tests: XCTestCase {

    private func full() -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 100)
        record.acceptedZone = "Asia/Tokyo"
        record.ownerUID = 501
        record.prebootOriginal = HelperOriginals.Entry(value: "/var/db/timezone/zoneinfo/America/Los_Angeles", at: 100)
        record.zoneGuardRewrites = [1_000, 1_060]
        record.frozen = [FrozenRecord(pid: 4_321, startTime: 1_764_590_400.25, bundleID: "com.apple.Safari"),
                         FrozenRecord(pid: 4_400, startTime: 1_764_590_401, bundleID: "com.apple.Safari")]
        record.confirmedPair = ConfirmedPair(nodeEpoch: 7, zone: "Asia/Tokyo", at: 1_200)
        return record
    }

    func testEveryNewFieldSurvivesTheFile() throws {
        let record = full()
        let data = try record.encoded()
        XCTAssertEqual(try HelperRecord.decode(data), record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["ownerUID", "prebootOriginal", "zoneGuardRewrites", "frozen", "confirmedPair"] {
            XCTAssertNotNil(object[key], key)
        }
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
    }

    func testARecordOfSchemaOneReadsWithNothingRecordedAndIsWrittenBackAsSchemaTwo() throws {
        let old = try HelperRecord.decode(Data(#"""
            {"schemaVersion": 1, "originals": {"zoneLink": {"value": "/var/db/timezone/zoneinfo/Asia/Shanghai", "at": 5}},
             "acceptedZone": "Asia/Tokyo", "following": "following", "regionChanges": [10], "enabled": true, "protectedApps": []}
            """#.utf8))
        XCTAssertNil(old.ownerUID)
        XCTAssertNil(old.prebootOriginal)
        XCTAssertEqual(old.zoneGuardRewrites, [])
        XCTAssertEqual(old.frozen, [])
        XCTAssertNil(old.confirmedPair)
        XCTAssertEqual(old.acceptedZone, "Asia/Tokyo")
        XCTAssertEqual(old.regionChanges, [10])
        // Written back, it says schema 2: a helper of schema 1 will not read it and lose the list
        // of stopped processes.
        XCTAssertEqual(old.schemaVersion, HelperRecord.currentSchema)
        XCTAssertThrowsError(try HelperRecord.decode(Data(#"{"schemaVersion": 3}"#.utf8))) { error in
            XCTAssertEqual(error as? HelperRecordError, .newerSchema(3))
        }
    }

    func testAPairThatCannotBeReadIsNoPairAndCostsNothingElse() throws {
        for pair in [#""a pair""#, #"{"nodeEpoch": "seven", "zone": "Asia/Tokyo", "at": 1}"#, #"{"zone": "Asia/Tokyo"}"#, "[]"] {
            let record = try HelperRecord.decode(Data(#"{"schemaVersion": 2, "acceptedZone": "Asia/Tokyo", "confirmedPair": \#(pair)}"#.utf8))
            XCTAssertNil(record.confirmedPair, pair)
            XCTAssertEqual(record.acceptedZone, "Asia/Tokyo", pair)
        }
    }

    func testTheListsAreWrittenEvenEmptyAndAFileWithoutThemReadsEmpty() throws {
        let text = String(decoding: try HelperRecord().encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains(#""zoneGuardRewrites" : ["#), text)
        XCTAssertTrue(text.contains(#""frozen" : ["#), text)
        XCTAssertFalse(text.contains("ownerUID"))
        XCTAssertFalse(text.contains("confirmedPair"))
        let read = try HelperRecord.decode(Data(#"{"schemaVersion": 2, "zoneGuardRewrites": [1, 2.5], "frozen": []}"#.utf8))
        XCTAssertEqual(read.zoneGuardRewrites, [1, 2.5])
        XCTAssertEqual(try HelperRecord.decode(Data(#"{"schemaVersion": 2}"#.utf8)), HelperRecord())
        // A list of frozen processes that cannot be read makes the record unreadable: guessing
        // would leave processes stopped that nothing continues.
        XCTAssertThrowsError(try HelperRecord.decode(Data(#"{"schemaVersion": 2, "frozen": [{"pid": "x"}]}"#.utf8)))
    }

    func testTheRecordPrintsNothingItHolds() {
        let record = full()
        var dumped = ""
        dump(record, to: &dumped)
        for printed in [String(describing: record), String(reflecting: record), dumped, String(describing: record.prebootOriginal as Any)] {
            for secret in ["Shanghai", "Los_Angeles", "Tokyo", "501", "4321", "Safari"] {
                XCTAssertFalse(printed.contains(secret), "\(secret) in \(printed)")
            }
        }
        let described = String(describing: record)
        for part in ["an owner", "the Preboot original recorded", "2 zone guard rewrites", "2 frozen processes", "a confirmed pair"] {
            XCTAssertTrue(described.contains(part), described)
        }
    }
}
