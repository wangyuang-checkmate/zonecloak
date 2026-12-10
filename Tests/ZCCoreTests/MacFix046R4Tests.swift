import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, round 4 of the review of the macOS layer: pf's reference a restore gave back leaves the
/// record at once, whatever the anchor reads after it; every earlier apply's reference not given
/// back yet is offered to the next release, not only the last one.
///
/// Each test here fails on wip046-r3: the function it calls did not exist there
/// (`TunnelGuard.entryAfterRelease`) or took one earlier reference only (`tokensToRelease(earlier:)`
/// was a `String?`).
final class MacFix046R4Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let node4 = IPAddress("198.51.100.9")!

    // MARK: S2. A reference given back leaves the record at once

    func testAReferenceGivenBackLeavesTheRecordWhileTheRulesStayOnRecord() {
        let entry = TunnelGuardEntry(token: "11", interfaces: ["en0"], nodes: [node4], at: t0)
        // The flush failed (or the stop's time ran out before the reading after it): the anchor
        // may still hold rules, but the reference was given back. The next start must not release
        // that value again (pf may have handed it to another tool); it flushes, since the rules
        // stay on record.
        let after = TunnelGuard.entryAfterRelease(entry, released: ["11"])
        XCTAssertNil(after?.token)
        XCTAssertEqual(after?.interfaces, ["en0"])
        XCTAssertEqual(after?.nodes, [node4])
        XCTAssertEqual(after?.at, t0)
        XCTAssertEqual(after?.holdsRules, true, "the next start still flushes")
        // pf no longer lists it after the restore: gone, too (a later value it lists is another tool's).
        XCTAssertNil(TunnelGuard.entryAfterRelease(entry, released: [], listedAfter: ["12"])?.token)
        // Not given back and still listed, or not read: it stays for the next release.
        XCTAssertEqual(TunnelGuard.entryAfterRelease(entry, released: [], listedAfter: ["11"]), entry)
        XCTAssertEqual(TunnelGuard.entryAfterRelease(entry, released: []), entry, "not read: kept")
        XCTAssertEqual(TunnelGuard.entryAfterRelease(entry, released: ["12"]), entry, "another reference given back")
        // Nothing on record, or no reference on it: unchanged.
        XCTAssertNil(TunnelGuard.entryAfterRelease(nil, released: ["11"]))
        let noToken = TunnelGuardEntry(token: nil, interfaces: ["en0"], nodes: [node4], at: t0)
        XCTAssertEqual(TunnelGuard.entryAfterRelease(noToken, released: ["11"]), noToken)
    }

    func testAPauseAndALaterVersionsFieldsStayWhenTheReferenceLeaves() {
        var entry = TunnelGuardEntry(token: "11", interfaces: ["en0"], nodes: [node4], at: t0, pausedUntil: t0 + 600)
        entry.unknownFields = ["later": .string("x")]
        let after = TunnelGuard.entryAfterRelease(entry, released: ["11"])
        XCTAssertEqual(after?.pausedUntil, t0 + 600)
        XCTAssertEqual(after?.unknownFields, ["later": .string("x")])
        XCTAssertNil(after?.token)
        // Once the anchor reads empty too, the restore's own rule keeps only the pause.
        XCTAssertEqual(TunnelGuard.entryAfterRestore(after, now: t0 + 10)?.pausedUntil, t0 + 600)
    }

    // MARK: S4. Every earlier reference not given back is offered

    func testTwoReplacementsWithoutAReleaseOfferBothEarlierReferences() {
        // Apply A took 11; apply B replaced it on record with 12 and could not give 11 back; apply
        // C replaced 12 with 13 and could not give 12 back either. Both are offered.
        let listed: Set<String> = ["11", "12", "13"]
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "13", pending: nil, earlier: ["11", "12"], listed: listed), ["13", "11", "12"])
        // Each only while pf lists it, never one given back already, never twice.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "13", pending: nil, earlier: ["11", "12"], listed: ["12", "13"]), ["13", "12"])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "13", pending: nil, earlier: ["11", "12"], listed: listed, released: ["11"]),
                       ["13", "12"])
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "13", pending: "12", earlier: ["12", "13"], listed: listed), ["13", "12"])
        // Not read: none.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: "13", pending: nil, earlier: ["11", "12"], listed: nil), [])
        // The order does not depend on the set's: sorted.
        XCTAssertEqual(TunnelGuard.tokensToRelease(recorded: nil, pending: nil, earlier: ["9", "10", "2"], listed: ["2", "9", "10"]),
                       ["10", "2", "9"])
    }
}
